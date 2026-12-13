import XCTest
@testable import Biblifilm
@MainActor
final class ScrubProbe: XCTestCase {
    func testRealFiles() async throws {
        let files = [
            "/Volumes/Save Disk MSI/Medias/Films/Blade.Runner.2049.2017.MULTi.1080p.HMAX.WEB.DDP.H265-THESYNDiCATE.mkv",
            "/Volumes/Save Disk MSI/Medias/Films/Freddy/A Nightmare on Elm Street 1984 Multi Remux DVD MPEG2 AC3-LuCarD84.mkv",
        ]
        for f in files {
            let url = URL(fileURLWithPath: f)
            let t0 = Date()
            guard let g = FrameGrabber(url: url, size: CGSize(width: 336, height: 189)) else { print("PROBE no grabber", f); continue }
            g.play()
            var waited = 0
            while g.frameCount == 0 && waited < 300 { try await Task.sleep(nanoseconds: 50_000_000); waited += 1 }
            print("PROBE first frame", g.frameCount, String(format: "%.1fs", Date().timeIntervalSince(t0)), url.lastPathComponent.prefix(30))
            let before = g.time
            let t1 = Date()
            g.seek(toPosition: 0.5)
            var landedAfter = -1.0
            for _ in 0..<1000 { if g.time != before && g.time > 1000 { landedAfter = Date().timeIntervalSince(t1); break }; try await Task.sleep(nanoseconds: 30_000_000) }
            print("PROBE seek landed after", landedAfter, "time", g.time)
            g.pause()
        }
    }
}
