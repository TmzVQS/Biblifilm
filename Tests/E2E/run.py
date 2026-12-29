#!/usr/bin/env python3
"""End-to-end tests: the real app, a real VLC, real files, real quits.

Run through ./Tests/E2E/run.sh, which builds the debug app first. Every
scenario launches Biblifilm against a throwaway data folder and a separate
bundle id, so the real watch history and settings are never touched. The app
window shows up on screen while this runs; leave it be.

    ./Tests/E2E/run.sh                 # everything
    ./Tests/E2E/run.sh quit_menu next  # only the named scenarios
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = os.path.join(ROOT, ".build", "e2e", "BiblifilmE2E.app")
BINARY = os.path.join(APP, "Contents", "MacOS", "Biblifilm")
BUNDLE_ID = "com.biblifilm.e2e"
SAMPLE_SECONDS = 40

WORK = tempfile.mkdtemp(prefix="biblifilm-e2e-")
MEDIA = os.path.join(WORK, "media")
EP1 = os.path.join(MEDIA, "Testshow.S01E01.mp4")
EP2 = os.path.join(MEDIA, "Testshow.S01E02.mp4")
FILM = os.path.join(MEDIA, "Testfilm.2001.mp4")
# Two episodes of different lengths, so one's length showing up on the other is caught.
LONG_EP = os.path.join(MEDIA, "Slowshow.S01E01.mp4")
SHORT_EP = os.path.join(MEDIA, "Slowshow.S01E02.mp4")
SHORT_SECONDS = 24
# A real film (on a NAS, an external disk…) for the film scenarios, instead of the generated sample.
FILM = os.environ.get("BIBLIFILM_E2E_FILM") or FILM


# ---------------------------------------------------------------- plumbing

class Failure(Exception):
    pass


def check(condition, message):
    if not condition:
        raise Failure(message)


def make_samples():
    os.makedirs(MEDIA, exist_ok=True)
    maker = os.path.join(ROOT, "Tests", "E2E", "make-sample.swift")
    first = EP1
    subprocess.run(["swift", "-suppress-warnings", maker, first, str(SAMPLE_SECONDS)],
                   check=True, cwd=WORK)
    shutil.copy(first, EP2)
    shutil.copy(first, LONG_EP)
    subprocess.run(["swift", "-suppress-warnings", maker, SHORT_EP, str(SHORT_SECONDS)],
                   check=True, cwd=WORK)
    # A real film given through BIBLIFILM_E2E_FILM is only ever read: the sample goes to our own
    # folder, never over it (an earlier version did exactly that).
    if os.path.dirname(FILM) == MEDIA:
        shutil.copy(first, FILM)


class App:
    """One launch of the app, against its own data folder."""

    def __init__(self, support, play, extra_env=None):
        self.support = support
        os.makedirs(support, exist_ok=True)
        # A state left by the previous launch would answer the first wait.
        try:
            os.remove(os.path.join(support, "e2e-state.json"))
        except OSError:
            pass
        env = dict(os.environ,
                   BIBLIFILM_SUPPORT_DIR=support,
                   BIBLIFILM_E2E_PLAY="|".join(play), **(extra_env or {}))
        self.log = open(os.path.join(support, "stdout.log"), "ab")
        self.proc = subprocess.Popen([BINARY], env=env, stdout=self.log,
                                     stderr=subprocess.STDOUT)

    def state(self):
        try:
            with open(os.path.join(self.support, "e2e-state.json")) as f:
                return json.load(f)
        except (OSError, ValueError):
            return {}

    def wait_for(self, predicate, what, timeout=30):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if self.proc.poll() is not None:
                raise Failure(f"app exited ({self.proc.returncode}) while waiting for {what}")
            state = self.state()
            if state and predicate(state):
                return state
            time.sleep(0.25)
        raise Failure(f"timed out waiting for {what}; last state {self.state()}")

    def wait_until_time(self, seconds, item=None):
        return self.wait_for(
            lambda s: s.get("time", 0) >= seconds and s.get("isPlaying")
                      and (item is None or s.get("current") == item),
            f"playback to reach {seconds}s" + (f" in {os.path.basename(item)}" if item else ""))

    def send(self, command):
        script = ('ObjC.import("Foundation");'
                  '$.NSDistributedNotificationCenter.defaultCenter'
                  '.postNotificationNameObjectUserInfoDeliverImmediately('
                  f'"com.biblifilm.e2e.command", {json.dumps(command)}, $(), true)')
        subprocess.run(["osascript", "-l", "JavaScript", "-e", script],
                       check=True, capture_output=True)

    def wait_exit(self, timeout=15):
        try:
            self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.kill()
            raise Failure("app did not quit")
        finally:
            self.log.close()

    def kill(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()

    def records(self):
        path = os.path.join(self.support, "watch-state.json")
        try:
            with open(path) as f:
                return json.load(f)
        except OSError:
            return {}


def resumable(record):
    """Mirror of WatchRecord.isResumable."""
    if not record or record.get("duration", 0) <= 0:
        return False
    progress = record["position"] / record["duration"]
    return record["position"] > 5 and progress < 0.92


# --------------------------------------------------------------- scenarios

def leave_and_check(name, leave, slack=0.75):
    """Play to ~8s, leave the way `leave` says, and expect the exact spot kept.

    The app also saves every couple of seconds while playing, so "something
    was saved" proves nothing; what is checked is that the position recorded
    is the one at the moment of leaving, give or take `slack` seconds.
    """
    support = os.path.join(WORK, name)
    app = App(support, [EP1])
    try:
        app.wait_until_time(8)
        left_at = leave(app)
    finally:
        app.kill()
    record = app.records().get(EP1)
    check(record is not None, f"nothing recorded for the episode: {app.records()}")
    check(record["position"] >= left_at - slack,
          f"saved {record['position']:.1f}s but left at {left_at:.1f}s")
    check(resumable(record), f"record not resumable: {record}")
    return support


def quit_menu():
    """⌘Q: the Quit menu item is NSApp.terminate(_:)."""
    def leave(app):
        app.wait_until_time(9.6)
        left_at = app.state()["time"]
        app.send("terminate")
        app.wait_exit()
        return left_at
    leave_and_check("quit_menu", leave)


def quit_keyboard():
    """A real ⌘Q keystroke, through the menu's key equivalent."""
    def leave(app):
        app.wait_until_time(9.6)
        left_at = app.state()["time"]
        app.send("cmdq")
        app.wait_exit()
        return left_at
    leave_and_check("quit_keyboard", leave)


def quit_fullscreen():
    """⌘Q while the film is full screen."""
    def leave(app):
        app.send("fullscreen")
        time.sleep(3)
        state = app.wait_until_time(app.state()["time"] + 1)
        app.send("cmdq")
        app.wait_exit()
        return state["time"]
    leave_and_check("quit_fullscreen", leave)


def quit_paused():
    """⌘Q after pausing."""
    def leave(app):
        app.send("pause")
        state = app.wait_for(lambda s: not s.get("isPlaying"), "pause")
        time.sleep(3)   # past the periodic save, which skips a still clock
        app.send("terminate")
        app.wait_exit()
        return state["time"]
    leave_and_check("quit_paused", leave)


def quit_appleevent():
    """Quit from the Dock, a logout or a shutdown: the 'quit' Apple Event."""
    def leave(app):
        app.wait_until_time(9.6)
        left_at = app.state()["time"]
        result = subprocess.run(
            ["osascript", "-e", f'tell application id "{BUNDLE_ID}" to quit'],
            capture_output=True, timeout=20)
        check(result.returncode == 0,
              f"osascript refused: {result.stderr.decode().strip()}")
        app.wait_exit()
        return left_at
    leave_and_check("quit_appleevent", leave)


def sigterm():
    """`kill`, or anything else that sends SIGTERM."""
    def leave(app):
        app.wait_until_time(9.6)
        left_at = app.state()["time"]
        app.proc.send_signal(signal.SIGTERM)
        app.wait_exit()
        return left_at
    leave_and_check("sigterm", leave)


def force_quit():
    """Force quit (SIGKILL): nothing can run, but at most a few seconds go."""
    def leave(app):
        app.wait_until_time(12)
        left_at = app.state()["time"]
        app.proc.send_signal(signal.SIGKILL)
        app.wait_exit()
        return left_at
    leave_and_check("force_quit", leave, slack=4)


def close_window():
    """The red button / ⌘W during playback, which quits the app."""
    def leave(app):
        app.wait_until_time(9.6)
        left_at = app.state()["time"]
        app.send("closeWindow")
        app.wait_exit()
        return left_at
    leave_and_check("close_window", leave)


def escape():
    """Échap / the back chevron, then quit."""
    def leave(app):
        app.wait_until_time(9.6)
        left_at = app.state()["time"]
        app.send("close")
        app.wait_for(lambda s: s.get("current") == "", "player to close")
        app.send("terminate")
        app.wait_exit()
        return left_at
    leave_and_check("escape", leave)


def resume_after_quit():
    """Quit mid-film, relaunch: playback picks up where it stopped."""
    support = os.path.join(WORK, "resume_after_quit")
    app = App(support, [FILM])
    try:
        app.wait_until_time(10)
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    saved = app.records()[FILM]["position"]

    app = App(support, [FILM])
    try:
        state = app.wait_for(lambda s: s.get("time", 0) > 0 and s.get("isPlaying"),
                             "playback to start")
        check(state["time"] >= saved - 2,
              f"started at {state['time']:.1f}s instead of resuming near {saved:.1f}s")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()


def next_episode():
    """The 'épisode suivant' button leaves a half-watched episode to resume, not seen."""
    support = os.path.join(WORK, "next_episode")
    app = App(support, [EP1, EP2])
    try:
        app.wait_until_time(5, EP1)
        app.send("next")
        app.wait_until_time(6, EP2)
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    records = app.records()
    first = records.get(EP1, {})
    check(first.get("watched") is not True, f"episode 1 marked seen after 5s of it: {first}")
    check(resumable(first), f"episode 1 not offered for resume: {first}")
    check(resumable(records.get(EP2)), f"episode 2 position lost: {records.get(EP2)}")


def next_in_credits():
    """'Épisode suivant' in the credits (past 92 %) does count the episode as seen."""
    support = os.path.join(WORK, "next_in_credits")
    app = App(support, [EP1, EP2])
    try:
        app.wait_until_time(2, EP1)
        app.wait_for(lambda s: s.get("duration", 0) > 0, "duration")
        app.send(f"seek {SAMPLE_SECONDS - 2.5}")
        app.wait_until_time(SAMPLE_SECONDS - 2.4, EP1)
        app.send("next")
        app.wait_until_time(2, EP2)
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    first = app.records().get(EP1, {})
    check(first.get("watched") is True, f"episode 1 not seen after skipping its credits: {first}")


def check_short_episode(records, played_seconds):
    """The second episode carries its own length and nothing of the first's."""
    second = records.get(SHORT_EP, {})
    check(abs(second.get("duration", 0) - SHORT_SECONDS) < 1.5,
          f"episode 2 recorded with a length of {second.get('duration')}s instead of {SHORT_SECONDS}s: {second}")
    check(second.get("watched") is not True, f"episode 2 marked seen after {played_seconds}s of it: {second}")
    check(second.get("position", 0) <= played_seconds + 3,
          f"episode 2 at {second.get('position')}s after {played_seconds}s of it: {second}")


SLOW_SERVER = {"BIBLIFILM_E2E_LOOKUP_DELAY": "2"}


def next_slow_server():
    """'Épisode suivant' while the server takes its time: the next episode gets its own length."""
    support = os.path.join(WORK, "next_slow_server")
    app = App(support, [LONG_EP, SHORT_EP], SLOW_SERVER)
    try:
        app.wait_until_time(20, LONG_EP)
        app.send("next")
        state = app.wait_until_time(3, SHORT_EP)
        check(abs(state["duration"] - SHORT_SECONDS) < 1.5,
              f"player shows a length of {state['duration']}s for a {SHORT_SECONDS}s episode")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    check_short_episode(app.records(), 4)


def end_slow_server():
    """An episode rolling over while the server takes its time: the next one is neither seen nor skipped."""
    support = os.path.join(WORK, "end_slow_server")
    app = App(support, [LONG_EP, SHORT_EP], SLOW_SERVER)
    try:
        app.wait_until_time(2, LONG_EP)
        app.wait_for(lambda s: s.get("duration", 0) > 0, "duration")
        app.send(f"seek {SAMPLE_SECONDS - 4}")
        state = app.wait_until_time(3, SHORT_EP)
        check(abs(state["duration"] - SHORT_SECONDS) < 1.5,
              f"player shows a length of {state['duration']}s for a {SHORT_SECONDS}s episode")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    records = app.records()
    check(records.get(LONG_EP, {}).get("watched") is True, f"episode 1 not seen at its end: {records.get(LONG_EP)}")
    check_short_episode(records, 4)


def end_of_file():
    """Playing to the end marks the episode seen and rolls on to the next."""
    support = os.path.join(WORK, "end_of_file")
    app = App(support, [EP1, EP2])
    try:
        app.wait_until_time(3, EP1)
        app.wait_for(lambda s: s.get("duration", 0) > 0, "duration")
        app.send(f"seek {SAMPLE_SECONDS - 4}")
        app.wait_until_time(2, EP2)
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    check(app.records().get(EP1, {}).get("watched") is True,
          f"episode 1 not seen after playing to the end: {app.records().get(EP1)}")


def rewatch_resume():
    """A film seen before, restarted and left half way, resumes there."""
    support = os.path.join(WORK, "rewatch_resume")
    app = App(support, [FILM])
    try:
        app.wait_until_time(3)
        length = app.wait_for(lambda s: s.get("duration", 0) > 0, "duration")["duration"]
        app.send(f"seek {length - 3}")
        app.wait_for(lambda s: s.get("current") == "", "film to end")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    check(app.records().get(FILM, {}).get("watched") is True, "film not seen at the end")

    # Seen: it starts over from the top. Leave it at ~8s.
    app = App(support, [FILM])
    try:
        app.wait_until_time(8)
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    record = app.records().get(FILM)
    check(record.get("watched") is True, f"rewatch: 'seen' lost: {record}")

    # Back again: it should pick up at ~8s, not start over once more.
    app = App(support, [FILM])
    try:
        state = app.wait_for(lambda s: s.get("time", 0) > 0 and s.get("isPlaying"),
                             "playback to start")
        check(state["time"] >= record["position"] - 2,
              f"rewatch restarted at {state['time']:.1f}s instead of "
              f"{record['position']:.1f}s")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()


def server_env():
    return {k: os.environ[k] for k in ("BIBLIFILM_E2E_SERVER", "BIBLIFILM_E2E_SERVER_TOKEN") if k in os.environ}


def served():
    """A film from a NAS, through the media server as an encoded stream: it plays in French, the
    audio can be changed, and the viewing is kept. Needs a server and BIBLIFILM_E2E_FILM."""
    if not server_env():
        print("  (pas de serveur : ignoré)")
        return
    support = os.path.join(WORK, "served")
    app = App(support, [FILM], dict(server_env(), BIBLIFILM_E2E_QUALITY="20000000"))
    try:
        state = app.wait_until_time(3)
        check(state.get("served"), f"not played through the server: {state}")
        check("/master.m3u8" in state.get("media", ""), f"not the server's stream: {state.get('media')}")
        tracks = dict(t.split("=", 1) for t in state["audioTracks"])
        chosen = tracks.get(str(state["currentAudio"]), "")
        check(any(w in chosen for w in ("VFF", "French", "Français", "[fr")), f"French not chosen: {state['currentAudio']} of {tracks}")
        other = next(int(i) for i in tracks if int(i) != state["currentAudio"])
        app.send(f"seek 60")
        app.wait_until_time(61)
        app.send(f"audio {other}")
        state = app.wait_for(lambda s: s.get("currentAudio") == other and s.get("time", 0) > 61 and s.get("isPlaying"),
                             "the other audio track, at the same moment", timeout=60)
        print(f"  {state['served']} · audio {tracks[str(other)]} à {state['time']:.0f}s")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()


def served_direct():
    """A film from a NAS, read from the server as the file itself (the default): jumps land fast
    and add up, a pause pressed while it loads holds, the bar shows what is loaded ahead, and the
    audio changes in place. Needs a server and BIBLIFILM_E2E_FILM (a path the server knows)."""
    if not server_env():
        print("  (pas de serveur : ignoré)")
        return
    support = os.path.join(WORK, "served_direct")
    app = App(support, [FILM], server_env())
    try:
        start = time.time()
        state = app.wait_until_time(3)
        print(f"  démarrage {time.time() - start:.1f}s · {state['served']}")
        check(state.get("served"), f"not played through the server: {state}")
        check("/stream" in state.get("media", ""), f"not the file itself: {state.get('media')}")
        media = state["media"]
        state = app.wait_for(lambda s: s.get("bufferedUntil", -1) > s.get("time", 0) + 30,
                             "half a minute loaded ahead", timeout=40)
        print(f"  chargé jusqu'à {state['bufferedUntil']:.0f}s à {state['time']:.0f}s")

        # A long jump forward, timed.
        app.send("seek 1500")
        start = time.time()
        state = app.wait_for(lambda s: 1500 <= s.get("time", 0) and s.get("isPlaying")
                             and s.get("seekTarget", -1) < 0 and not s.get("isBuffering"), "the jump to 1500s", timeout=20)
        print(f"  saut à 25 min : {time.time() - start:.1f}s")
        check(state["bufferedUntil"] >= 1495, f"loaded part not moved with the jump: {state['bufferedUntil']}")

        # Three quick presses of → add up to thirty seconds.
        for _ in range(3):
            app.send("skip 10")
        state = app.wait_for(lambda s: s.get("time", 0) >= 1528 and s.get("isPlaying")
                             and s.get("seekTarget", -1) < 0, "three skips adding up", timeout=20)
        check(state["time"] < 1545, f"skips did not add up to 30s: {state['time']}")

        # Pause pressed while a jump is still loading: it holds once loaded.
        app.send("seek 3000")
        app.send("toggle")
        time.sleep(8)
        state = app.state()
        check(state.get("pausedByUser") and not state.get("isPlaying") and not state.get("wantsToPlay"),
              f"pause during loading did not hold: {state}")
        check(abs(state["time"] - 3000) < 8, f"paused away from the jump: {state['time']}")
        app.send("toggle")
        state = app.wait_until_time(3002)
        print(f"  pause pendant le chargement tenue, reprise à {state['time']:.0f}s")

        # The audio changes in place: same file, no reload.
        tracks = dict(t.split("=", 1) for t in state["audioTracks"])
        if len(tracks) > 1:
            other = next(int(i) for i in tracks if int(i) != state["currentAudio"])
            app.send(f"audio {other}")
            state = app.wait_for(lambda s: s.get("currentAudio") == other and s.get("isPlaying"), "the other audio")
            check(state["media"] == media, "audio change reloaded the film")
            print(f"  audio → {tracks[str(other)]} · sous-titres {len(state['subtitleTracks'])}")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    record = app.records().get(FILM, {})
    check(abs(record.get("position", 0) - state["time"]) < 10, f"viewing not kept: {record}")


def served_fallback():
    """The file itself cannot be had from the server: the film plays anyway, as an encoded stream."""
    if not server_env():
        print("  (pas de serveur : ignoré)")
        return
    support = os.path.join(WORK, "served_fallback")
    app = App(support, [FILM], dict(server_env(), BIBLIFILM_E2E_BREAK_DIRECT="1"))
    try:
        start = time.time()
        state = app.wait_until_time(3)
        check("/master.m3u8" in state.get("media", ""), f"not the encoded stream: {state.get('media')}")
        check(not state.get("failure"), f"error shown: {state['failure']}")
        print(f"  {state['served']} après {time.time() - start:.1f}s")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()


SERVED_EPISODES = [p for p in os.environ.get("BIBLIFILM_E2E_SERVED_EPISODES", "").split("|") if p]


def served_session():
    env = {k: os.environ[k] for k in ("BIBLIFILM_E2E_SERVER", "BIBLIFILM_E2E_SERVER_TOKEN") if k in os.environ}
    return env if env and len(SERVED_EPISODES) == 2 else None


def served_next():
    """Two episodes through the media server, 'épisode suivant' part way through the first: the
    first stays to resume, the second carries its own length. Needs BIBLIFILM_E2E_SERVED_EPISODES
    ("first|second", paths as the server sees them) and a server."""
    env = served_session()
    if not env:
        print("  (pas de serveur : ignoré)")
        return
    first, second = SERVED_EPISODES
    support = os.path.join(WORK, "served_next")
    app = App(support, [first, second], env)
    try:
        state = app.wait_until_time(3, first)
        check(state.get("served"), f"not played through the server: {state}")
        first_length = state["duration"]
        app.send("seek 1200")
        app.wait_until_time(1202, first)
        app.send("next")
        state = app.wait_until_time(3, second)
        app.wait_for(lambda s: s.get("duration", 0) > 0 and s.get("current") == second, "second length")
        state = app.state()
        check(state.get("served"), f"second episode not played through the server: {state}")
        check(abs(state["duration"] - first_length) > 5,
              f"second episode shows the first one's length ({state['duration']}s)")
        print(f"  {os.path.basename(first)[:22]} {first_length:.1f}s → {os.path.basename(second)[:22]} {state['duration']:.1f}s")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    records = app.records()
    one, two = records.get(first, {}), records.get(second, {})
    check(one.get("watched") is not True and resumable(one), f"first episode not left to resume: {one}")
    check(two.get("watched") is not True and abs(two.get("duration", 0) - state["duration"]) < 1,
          f"second episode recorded wrong: {two}")


def served_end():
    """An episode through the media server played to its end: the next one starts with its own
    length, neither seen nor skipped."""
    env = served_session()
    if not env:
        print("  (pas de serveur : ignoré)")
        return
    first, second = SERVED_EPISODES
    support = os.path.join(WORK, "served_end")
    app = App(support, [first, second], env)
    try:
        state = app.wait_until_time(3, first)
        first_length = state["duration"]
        app.send(f"seek {first_length - 6}")
        state = app.wait_until_time(5, second)
        check(abs(state["duration"] - first_length) > 5,
              f"second episode shows the first one's length ({state['duration']}s)")
        print(f"  fin à {first_length:.1f}s → suivant {state['duration']:.1f}s à {state['time']:.0f}s")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()
    records = app.records()
    check(records.get(first, {}).get("watched") is True, f"first episode not seen at its end: {records.get(first)}")
    two = records.get(second, {})
    check(two.get("watched") is not True and two.get("position", 0) < 60, f"second episode recorded wrong: {two}")


def scrub_preview():
    """The seek-bar vignette shows the right still, and no hidden window.

    The stills come from a second VLC player. It used to draw into a real
    window parked off screen, which Mission Control then left stuck on the
    desktop; it now draws into memory, so no window of ours may lie outside
    the displays.
    """
    support = os.path.join(WORK, "scrub_preview")
    app = App(support, [FILM])
    try:
        app.wait_until_time(2)
        app.wait_for(lambda s: s.get("duration", 0) > 0, "duration")
        seen = []
        for fraction in (0.2, 0.5, 0.8):
            app.send(f"preview {fraction}")
            state = app.wait_for(lambda s: s.get("preview") and s["preview"] not in seen,
                                 f"the still at {fraction}", timeout=40)  # the app's own patience over a network
            seen.append(state["preview"])
        # Back to a position already decoded: straight from the cache.
        app.send("preview 0.2")
        app.wait_for(lambda s: s.get("preview") == seen[0], "the cached still")
        stray = app.wait_for(lambda s: "strayWindows" in s, "window count")["strayWindows"]
        check(stray == 0, f"{stray} window(s) of ours parked off every display")
        width, height = map(int, seen[0].split("-")[0].split("x"))
        check(width >= 336 and abs(width / height - 16 / 9) < 0.02,
              f"still not in the film's 16:9 shape: {width}x{height}")
        app.send("terminate")
        app.wait_exit()
    finally:
        app.kill()


def account_spot(path, position=None):
    """The spot the server keeps for a film; writes one, as another device would, when given."""
    address, user, token = os.environ["BIBLIFILM_E2E_SERVER_TOKEN"].split("|")

    def ask(url, body=None):
        request = urllib.request.Request(address + url, data=json.dumps(body).encode() if body else None, headers={
            "Content-Type": "application/json",
            "Authorization": f'MediaBrowser Client="E2E", Device="E2E", DeviceId="e2e", Version="1", Token="{token}"'})
        with urllib.request.urlopen(request, timeout=15) as answer:
            return json.load(answer)

    items = ask(f"/Users/{user}/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video&Fields=Path")["Items"]
    item = next(i for i in items if i["Path"] == path)
    if position is not None:
        now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        ask(f"/UserItems/{item['Id']}/UserData?userId={user}",
            {"PlaybackPositionTicks": int(position * 1e7), "Played": False, "LastPlayedDate": now})
        return position
    return item["UserData"]["PlaybackPositionTicks"] / 1e7


def shared_history():
    """Left on one device, picked up on another; and a film left paused does not undo what was
    watched elsewhere meanwhile. Writes to the account's history: only on a server made for tests,
    named by BIBLIFILM_E2E_SYNC_FILM="path of a long film on that server"."""
    film = os.environ.get("BIBLIFILM_E2E_SYNC_FILM")
    if not film or "BIBLIFILM_E2E_SERVER_TOKEN" not in os.environ:
        print("  (pas de serveur de test : ignoré)")
        return
    env = dict(server_env(), BIBLIFILM_E2E_SYNC="1")
    account_spot(film, 600)

    first = App(os.path.join(WORK, "shared_history_1"), [film], env)
    try:
        state = first.wait_until_time(601)
        check(state["time"] < 640, f"started at {state['time']:.0f}s, not at the other device's 600s")
        first.send("seek 900")
        first.wait_until_time(905)
        first.send("terminate")
        first.wait_exit()
        left = first.records()[film]["position"]
    finally:
        first.kill()
    kept = account_spot(film)
    check(abs(kept - left) < 1, f"left at {left:.1f}s, the server has {kept:.1f}s")

    second = App(os.path.join(WORK, "shared_history_2"), [film], env)
    try:
        state = second.wait_until_time(left)
        check(state["time"] < left + 30, f"resumed at {state['time']:.0f}s, left at {left:.0f}s")
        second.send("pause")
        second.wait_for(lambda s: not s.get("isPlaying"), "pause")
        time.sleep(3)
        account_spot(film, 2000)   # watched on, on the first device
        second.send("sync")
        second.wait_for(lambda s: abs(s.get("time", 0) - 2000) < 8, "the paused film to follow")
        second.send("terminate")
        second.wait_exit()
    finally:
        second.kill()
    kept = account_spot(film)
    check(abs(kept - 2000) < 8, f"quitting a paused film took the account back to {kept:.0f}s")


def pause_resume():
    """A pause longer than the freeze delay is a pause: pressing play goes on from there, without reloading the film."""
    support = os.path.join(WORK, "pause_resume")
    app = App(support, [EP1])
    try:
        app.wait_until_time(5)
        for _ in range(int(os.environ.get("BIBLIFILM_E2E_PAUSES", 4))):   # one in seven went wrong: 22 to be sure
            app.send("pause")
            before = app.wait_for(lambda s: not s.get("isPlaying"), "pause")["time"]
            time.sleep(6.2)
            app.send("toggle")
            app.wait_for(lambda s: s.get("isPlaying") and s.get("time", 0) > before + 0.5, "playback to go on")
    finally:
        app.kill()
    log = os.path.join(support, "stalls.log")
    stalls = [l for l in open(log, errors="replace") if l.startswith("=====")] if os.path.exists(log) else []
    check(not stalls, f"a pause was taken for a freeze: {stalls}")


def next_resumes():
    """The next episode, begun earlier and not seen, goes on from where it was left."""
    support = os.path.join(WORK, "next_resumes")
    os.makedirs(support, exist_ok=True)
    with open(os.path.join(support, "watch-state.json"), "w") as f:
        json.dump({EP2: {"position": 20, "duration": SAMPLE_SECONDS, "watched": False, "lastPlayed": 0}}, f)
    app = App(support, [EP1, EP2])
    try:
        app.wait_until_time(4, EP1)
        app.send("next")
        state = app.wait_until_time(1, EP2)
        check(state["time"] > 15, f"restarted at {state['time']:.1f}s instead of 20s")
    finally:
        app.kill()


SCENARIOS = [pause_resume, next_resumes, quit_menu, quit_keyboard, quit_fullscreen, quit_paused, quit_appleevent, sigterm, force_quit,
             close_window, escape, resume_after_quit, next_episode, next_in_credits, end_of_file,
             next_slow_server, end_slow_server,
             rewatch_resume, scrub_preview, served, served_direct, served_fallback, served_next, served_end, shared_history]


def main():
    wanted = set(sys.argv[1:])
    check(os.path.exists(BINARY), f"{BINARY} missing -- run Tests/E2E/run.sh")
    make_samples()
    failures = 0
    for scenario in SCENARIOS:
        if wanted and scenario.__name__ not in wanted:
            continue
        start = time.time()
        try:
            scenario()
            print(f"✓ {scenario.__name__}  ({time.time() - start:.0f}s)")
        except Exception as error:  # noqa: BLE001 -- report and carry on
            failures += 1
            print(f"✗ {scenario.__name__}: {error}")
    if failures == 0:
        shutil.rmtree(WORK, ignore_errors=True)
    else:
        print(f"\n{failures} échec(s) ; journaux et données dans {WORK}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
