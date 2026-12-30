# Biblifilm

A macOS app that scans a folder for anything VLC can play, identifies each file
online (full title, episode name, synopsis, cover art) and plays it in VLC on click.

Styled after Music.app in dark mode.

<p align="center"><img src="docs/capture.png" width="760" alt="Bibliothèque de Biblifilm"></p>
<p align="center"><sub>Bibliothèque de démonstration : films, séries et affiches fictifs.</sub></p>

## Télécharger

**[⬇︎ Dernière version (macOS 14+, Apple Silicon)](https://github.com/TmzVQS/Biblifilm/releases/latest)** — décompressez, glissez Biblifilm.app dans Applications. Au premier lancement, autorisez-la dans Réglages Système → Confidentialité et sécurité → « Ouvrir quand même » (l'app n'est pas notarisée par Apple). Ensuite, l'app vérifie elle-même au lancement s'il existe une nouvelle version et propose de l'installer (menu de l'app → « Rechercher les mises à jour… »).

## Windows et Linux

Biblifilm existe aussi pour Windows et pour Linux : des applications natives en Rust ([egui](https://github.com/emilk/egui)), avec la même bibliothèque, les mêmes réglages et la même mise à jour intégrée. Les fichiers sont dans les mêmes [releases](https://github.com/TmzVQS/Biblifilm/releases) que la version Mac, un par plateforme.

- **Windows 10 ou 11 (64 bits)** : téléchargez `Biblifilm-<version>-windows-x64.zip`, décompressez-le où vous voulez et lancez `Biblifilm.exe`. Rien à installer. Au premier lancement, SmartScreen peut bloquer l'app (elle n'est pas signée) : **Informations complémentaires** → **Exécuter quand même**. La vidéo est lue dans la fenêtre par **libVLC**, comme sur Mac avec VLCKit : VLC est inclus dans le zip, rien à installer. Le code est sur la branche [`windows`](https://github.com/TmzVQS/Biblifilm/tree/windows/windows).
- **Linux x86_64** : téléchargez `Biblifilm-<version>-linux-x86_64.AppImage`, rendez-le exécutable (`chmod +x`) et lancez-le. La vidéo est lue dans la fenêtre par libmpv, inclus dans l'AppImage. Le code est sur la branche [`linux`](https://github.com/TmzVQS/Biblifilm/tree/linux/linux).

## iPad et iPhone

Biblifilm existe aussi pour **iPad et iPhone** (iOS / iPadOS 17+) : films sur l'appareil ou par le Wi-Fi depuis Jellyfin ou un NAS. Le fichier [`Biblifilm-iPad.ipa`](https://github.com/TmzVQS/Biblifilm/releases/latest/download/Biblifilm-iPad.ipa) (non signé, à signer avec votre propre compte Apple, par exemple avec [Mac Wi-Fi Signer](https://github.com/TmzVQS/MacWiFiSigner)) est dans la [dernière version](https://github.com/TmzVQS/Biblifilm/releases/latest) ; le code et les captures sont sur la branche [`ipadOS`](https://github.com/TmzVQS/Biblifilm/tree/ipadOS).

## Mon serveur maison

Pour voir ses films sur l'iPad, l'iPhone ou un autre Mac, il faut un petit serveur chez soi. Biblifilm
l'installe et le règle tout seul, sans rien connaître au sujet :

1. Au premier lancement, cliquez sur **Créer mon serveur maison** (ou, plus tard, **Réglages → Serveur**).
2. Choisissez un nom, un mot de passe et les dossiers à partager.
3. Patientez quelques minutes. La fenêtre donne ensuite l'adresse à entrer sur les autres appareils.

<p align="center"><img src="docs/serveur-maison.png" width="420" alt="Installation du serveur, étape par étape"></p>

Le serveur est [Jellyfin](https://jellyfin.org), gratuit et libre. Biblifilm le télécharge sur le site
officiel, vérifie qu'il est bien signé par le projet Jellyfin, l'installe dans Applications, crée le compte,
ajoute les dossiers et s'y connecte. Les films ne sont ni déplacés, ni envoyés sur Internet.

Ensuite, dans **Réglages → Serveur** :

- voir s'il est en marche, le démarrer, l'arrêter, le lancer avec la session ;
- ajouter ou retirer des dossiers partagés ;
- **Ouvrir Jellyfin dans le navigateur**, pour les réglages avancés ;
- **Supprimer Jellyfin de ce Mac**, en gardant ou non ses réglages. Les films et l'historique de Biblifilm
  restent.

Bon à savoir :

- S'il y a déjà un serveur Jellyfin sur le réseau, Biblifilm le signale et propose de s'y connecter : un
  seul suffit pour toute la maison.
- Le Mac qui sert les films doit rester allumé et ne pas se mettre en veille, et les appareils être sur le
  même réseau, ou reliés par Tailscale (ci-dessous).
- macOS peut demander si « Jellyfin Server » a le droit de lire vos dossiers : acceptez, sinon il ne verra
  aucun film.
- Il faut un compte administrateur et 1,5 Go de libre. Sous Windows et Linux, Jellyfin s'installe
  depuis [son site](https://jellyfin.org/downloads/).

## Hors de la maison

Pour regarder ses films dehors, installez [Tailscale](https://tailscale.com/download) (gratuit) sur le Mac qui
a les films et sur vos appareils, avec le même compte. Biblifilm fait le reste : le Mac laisse son adresse
Tailscale dans votre compte Jellyfin, les autres Biblifilm la reçoivent, puis passent tout seuls du réseau de
la maison à Tailscale, et inversement. Dehors, il suffit que Tailscale soit activé. Rien n'est ouvert sur
Internet et la box ne change pas. Le bouton **Tester** est dans **Réglages → Serveur**.

## Reprendre sur un autre appareil

Les Biblifilm pour Mac, iPad et iPhone connectés au même compte **Jellyfin** (**Réglages → Serveur**)
partagent leur historique : un épisode laissé sur un Mac se reprend au même endroit sur un autre, et les
épisodes vus le sont partout. L'échange se fait au lancement, au retour dans l'app, à la pause et à la
fermeture ; sans serveur, l'historique reste sur l'appareil et part au retour de la connexion. Si deux
appareils ont avancé chacun de leur côté, le visionnage le plus récent l'emporte. Seuls les films présents
dans une médiathèque du serveur sont concernés. Un interrupteur permet de s'en passer.

Les versions Windows et Linux ne se connectent pas encore à Jellyfin.

## Build

```bash
./build.sh          # fetches VLCKit if needed, produces dist/Biblifilm.app
./install.sh        # optional: copy it into /Applications
open dist/Biblifilm.app
```

The first build downloads VLCKit (~84 Mo) into `Frameworks/`.

## Sauvegarder et déplacer le projet

```bash
./package.sh                        # sources seules
./package.sh --with-data            # + réglages, historique, jaquettes
./package.sh --with-data --with-key # + la clé TMDB
```

Produit `~/Desktop/Biblifilm-<date>.tar.gz` (~5 Mo), contenant un `RESTORE.md`
qui explique la remise en route. VLCKit n'est jamais inclus : `build.sh` le
retélécharge. La clé TMDB est exclue par défaut.

To keep it around: drag `dist/Biblifilm.app` into `/Applications`.

Requires Xcode command line tools. VLC is optional — without it, files open in
whatever app macOS associates with them.

## First run

1. Click **Choisir un dossier…** (bottom of the sidebar) and pick your media folder.
   Subfolders are scanned too. Add as many folders as you like (**Ajouter un dossier…**,
   or **Réglages → Général**), on this Mac, on other disks or on a NAS.
2. Open **Réglages → Métadonnées** (⌘,) and paste a TMDB API key.
   Free from <https://www.themoviedb.org/settings/api>. Click **Tester la clé** to
   confirm it works.

Pasting a key is enough on its own: the app notices, forgets every recorded miss
and re-runs those lookups automatically. Successful matches are kept, so it only
retries what actually failed.

## Plusieurs dossiers, et un NAS

La bibliothèque peut réunir plusieurs dossiers : un sur le Mac, un sur un disque
externe, un sur un NAS. Ils s'ajoutent et se retirent dans **Réglages → Général**
(retirer un dossier ne supprime rien du disque). Un même fichier atteint par deux
dossiers n'apparaît qu'une fois.

Pour un NAS ou un autre ordinateur : **Se connecter à un NAS ou un PC…** (⌘K, en
bas de la barre latérale). Biblifilm liste les appareils qui partagent des fichiers
sur le réseau (Bonjour `_smb._tcp` : Mac, la plupart des NAS, PC Linux avec Samba),
ou accepte un nom ou une adresse (un PC Windows qui ne s'annonce pas). macOS
demande ensuite le nom et le mot de passe, puis le partage à ouvrir, avec ses
fenêtres habituelles ; il ne reste qu'à choisir le dossier. Biblifilm retient
l'adresse du partage et le remonte tout seul au lancement s'il ne l'est pas
(NetFS). Un dossier injoignable (NAS éteint, disque débranché) est signalé par un
bandeau avec **Réessayer** ; ses films reviennent dès qu'il réapparaît, et
l'historique de visionnage n'est jamais touché. Comme FSEvents ne voit pas les
fichiers ajoutés au NAS par un autre ordinateur, les dossiers réseau sont aussi
relus toutes les 5 minutes, et à chaque branchement de disque ou de partage.

## Sagas

Les films d'une même saga (collection TMDB : *Freddy Krueger*, *Vendredi 13*,
*Creed*…) sont réunis dans une vignette « Saga », comme les saisons d'une série,
dans l'ordre de sortie. Il en faut au moins deux dans la bibliothèque ; un film
seul reste une vignette à part. Les fiches trouvées avant la 1.4.1 apprennent leur
saga une fois, en arrière-plan, sans perdre les corrections faites à la main.
Nécessite une clé TMDB.

Un film que TMDB ne range dans aucune saga la rejoint si son titre commence par
son nom (le remake *Vendredi 13* de 2009). Pour corriger : clic droit sur un film
→ **Ranger dans une saga…** (une saga existante, une nouvelle, ou aucune), ou,
dans une saga, **Retirer de la saga**. Le choix est gardé d'une analyse à l'autre.

### Lecture par le serveur (comme Jellyfin)

Si un serveur Jellyfin tourne sur la machine qui garde les films, Biblifilm peut lui demander le
film plutôt que de le lire à travers le partage réseau : Réglages → **Serveur**, « Rechercher » trouve
le serveur, on se connecte avec son compte Jellyfin. Le film arrive alors même quand le partage n'est
pas monté. Les films des médiathèques Jellyfin apparaissent aussi dans la bibliothèque, avec
ceux des dossiers : plus besoin d'ajouter le dossier du NAS ni de monter son partage dans le Finder
(« Afficher les films du serveur dans la bibliothèque », activé par défaut). Biblifilm garde sa bibliothèque, ses jaquettes, ses sagas et son historique ; Jellyfin ne
fournit que le film.

Par défaut (« Fichier d'origine »), le serveur envoie le fichier tel quel, sans rien réencoder : VLC
le lit par morceaux comme un fichier local, donc un saut dans le film arrive en moins d'une seconde,
et toutes les pistes audio et sous-titres (y compris les .srt posés à côté) se changent sur place.
Une lecture anticipée charge plusieurs minutes d'avance, montrées en clair sur la barre. Si le fichier
ne s'ouvre pas ou bloque à répétition, Biblifilm passe seul à un flux réencodé (20 Mb/s). Les
qualités 20, 8 et 4 Mb/s font réencoder le film par le serveur, pour une connexion lente ou à
distance. Si le serveur ne répond pas ou n'a pas le film, il est lu directement, comme avant. Les
films doivent être dans une médiathèque de ce Jellyfin. Seules les parties stables de l'API de
Jellyfin sont utilisées (connexion, liste, fichier, flux HLS).

## Nouveaux fichiers : rien à faire

Le dossier est surveillé en continu (FSEvents, récursif). Un film ajouté pendant
que l'app tourne apparaît de lui-même en quelques secondes, déjà identifié avec
sa jaquette — sans relance ni analyse manuelle. Les événements sont regroupés
sur 4 secondes pour qu'un téléchargement en cours ne déclenche pas dix analyses.

L'analyse est incrémentale : les fiches déjà résolues sont conservées, seuls les
nouveaux fichiers sont cherchés en ligne. Désactivable dans **Réglages → Général**.

Either credential TMDB shows you works: the short v3 *API Key* or the long v4
*API Read Access Token*.

### Without a TMDB key

The app still works, falling back to TVmaze + Wikidata. That covers **TV shows
only** — films stay unidentified, and the app shows a banner saying so. Wikidata
is used to translate a localized title into the name TVmaze indexes, which is how
`Nicky Larson` resolves to `City Hunter`.

TVmaze is deliberately never consulted for films: it is a television database, so
searching it for a film returns confident-looking nonsense (`Black Hawk Down`
matched the documentary series *Surviving Black Hawk Down*). A wrong match is
worse than none, so films wait for TMDB.

When several shows share a name, the year in the filename decides:
`Monster.2004.S01E01` resolves to the 2004 anime, not the 2016 Korean drama.

### Ranking

TMDB's own result order is not reliable for exact titles — searching
`Independence Day` returns *Resurgence* (2016) above the 1996 original, and
`Monster` returns *Monster House* first. Results are therefore re-ranked here on
exact title agreement (accent- and punctuation-insensitive, against both the
localized and original title) and on the filename's year, with popularity used
only to break ties.

## What it does with filenames

Release names are parsed before any lookup — release groups, resolution, codec,
language and source tags are stripped:

| Filename | Detected |
|---|---|
| `[DragonMax] Nicky Larson - 001.mkv` | *Nicky Larson*, absolute episode 1 |
| `Breaking.Bad.S01E02.1080p.WEB-DL.x264-GRP.mkv` | *Breaking Bad*, S01E02 |
| `The Wire 3x04 - Amsterdam.avi` | *The Wire*, S03E04 |
| `Inception.2010.1080p.BluRay.x264.mkv` | *Inception* (2010), film |
| `Naruto Shippuden Ep 220 VOSTFR.mp4` | *Naruto Shippuden*, absolute episode 220 |
| `Twin Peaks/S01E03.mkv` | *Twin Peaks*, S01E03 (title from the folder) |
| `Monster.2004.S01E61.MULTi.WEB-FW.mkv` | *Monster* (2004), S01E61 |
| `Black Hawk Down  ( La Chute du faucon noir).avi` | *Black Hawk Down* |
| `Blade Runner 2049 (2017) 1080p.mkv` | *Blade Runner 2049* (2017) |

Anime-style absolute numbering (`- 001`) is mapped onto real seasons using the
show's season lengths, so episode 001 becomes S01E01 and the episode's actual
title is shown.

When the filename carries no show name, the parent folder is used instead —
unless the folder is only `Season 01`-style wording.

Got a wrong match? Select the item and click **Corriger** to type the real title
and re-run the lookup for that file alone.

## Séries : une tuile par saison

Les épisodes ne s'affichent pas un par un. Ils sont regroupés en **une tuile par
saison**, avec un effet de pile et le nombre d'épisodes en pastille.

- **Clic** sur une saison → la page de la saison : jaquette, synopsis, et la
  liste des épisodes. Cliquez un épisode pour le lancer (ou double-clic sur la
  ligne ; la sélection affiche ses infos à droite).
- **Lire la saison** enchaîne tous les épisodes dans une seule liste VLC.
- ⌘[ ou la flèche ← de la barre d'outils pour revenir à la bibliothèque.

### Films, OAV et bonus

Les hors-séries ne sont pas mélangés aux épisodes. `Nicky Larson - OAV - 01 -
Bay City Wars` allait sinon se faire passer pour l'épisode 1 et entrait en
collision avec le vrai. Ils forment leur propre tuile :

- **Films et hors-séries** : films, téléfilms, OAV, spéciaux
- **Bonus** : openings, endings, NCOP/NCED, génériques, making-of

Chaque ligne porte son vrai titre (« Bay City Wars », « La Mort de Ryo Saeba »),
pas le nom de fichier.

Un marqueur n'est reconnu qu'après un tiret séparateur, et les mots ambigus
(`Film`, `Movie`, `Special`) exigent en plus un numéro — sans quoi *The Movie
Critic* ou *Film Noir Collection* seraient pris pour des hors-séries.

Le tri **par Titre** classe sur le titre de la série ou du film — jamais sur le
titre de l'épisode — puis par numéro de saison.

## Reprise de lecture et épisodes vus

Biblifilm suit où vous en êtes, façon Netflix, et l'état survit à la fermeture
de l'app.

- **Retirer de « Reprendre »** (clic droit sur un film commencé) l'enlève de la liste, sans le marquer comme vu.
- Une **barre de progression** rose court en bas de la jaquette d'un titre commencé.
- Une **pastille ✓** marque un film ou une saison entièrement vus.
- Une saison affiche **« 5/28 vus »** et une progression cumulée.
- Le bouton devient **« Reprendre à 21:07 »**, ou **« Reprendre l'épisode 6 »**
  pour une saison — « Lire la saison » démarre au premier épisode non vu.
- La section **Reprendre** dans la barre latérale liste ce qui est commencé mais
  pas fini, le plus récent d'abord.
- Menu contextuel : marquer vu / non vu, à l'unité ou sur toute une saison,
  et « Lire depuis le début ».

La file d'attente d'un épisode vient toujours de sa **saison entière**, jamais
de ce qui est affiché : sous « Reprendre », une tuile ne contient que les
épisodes en cours, et lancer la lecture depuis là ne donnait donc aucune suite.

Un épisode est considéré comme vu au-delà de 92 % (le reste, c'est le générique) ;
le bouton « Épisode suivant » suit la même règle : passé avant le générique,
l'épisode garde sa position pour être repris (le menu contextuel le marque vu
à la main). La reprise est proposée dès 5 secondes de lecture. La position part du moteur
lui-même (pas d'un compteur mis à jour par notifications), elle est écrite au
maximum toutes les 2 secondes et seulement si elle a bougé — et une dernière
fois en quittant l'app, sinon un ⌘Q en pleine lecture perdait jusqu'à deux
secondes, ce qui suffit à faire disparaître une reprise en début d'épisode.

### Comment ça marche

Le lecteur est **intégré à l'app** : l'écran devient le film, sans fenêtre VLC
séparée. Le moteur est VLCKit (le cœur de VLC), donc tous vos codecs
fonctionnent — MKV, x265 10 bits, EAC3. L'état est écrit dans
`~/Library/Application Support/Biblifilm/watch-state.json`.

Commandes :

| | |
|---|---|
| **Deux doigts haut / bas** | volume (pas de 5, avec affichage à l'écran) |
| Espace | lecture / pause |
| ← / → | reculer / avancer de 10 s |
| ↑ / ↓ | volume |
| B | piste audio suivante |
| V | sous-titres suivants (dont « aucun ») |
| Échap | quitter le plein écran, sinon retour à la bibliothèque |
| Double-clic | plein écran |
| Clic | pause |

Échap suit la logique du système : en plein écran il rend d'abord sa taille
normale à la fenêtre, et c'est seulement depuis une fenêtre normale qu'il quitte
l'épisode. Un menu de pistes ouvert se referme en premier.

Les boutons **≋** et **💬** de la barre de lecture listent les pistes audio et
les sous-titres du fichier, avec « Aucun » en tête pour les sous-titres. VLC ne
les connaît qu'une fois le flux analysé : les listes se remplissent une seconde
après le démarrage, et sont relues sur le même tic de 400 ms que l'état de
lecture (une piste de sous-titres externe peut arriver plus tard encore).

Le choix suit la file d'attente. VLC renumérote les pistes à chaque fichier, donc
c'est le libellé (« Français VFi AC3 5.1 @ 448Kbps ») qui est mémorisé et
recherché dans l'épisode suivant. Il est réappliqué tant que la lecture n'a pas
vraiment démarré, parce que VLC peut activer sa propre piste par défaut juste
après avoir publié la liste ; une sélection manuelle l'annule, elle ne se fait
donc jamais écraser.

Tant qu'un film est **réellement en lecture**, l'app tient une assertion
`NoDisplaySleep` (la même que VLC) : l'écran ne s'éteint pas, l'économiseur ne
démarre pas et le Mac ne se verrouille pas au milieu d'un épisode. Elle est
relâchée dès la pause et en quittant le lecteur — un film en pause n'a aucune
raison de garder le Mac éveillé toute la nuit. `pmset -g assertions` la montre
pendant la lecture.

Les contrôles s'effacent après 3 secondes de lecture, **et le pointeur avec
eux** ; le moindre mouvement les ramène. Le geste de volume affiche seulement
son propre indicateur, sans réveiller la barre de lecture. À la fin d'un
épisode, le suivant démarre automatiquement.

`isPlaying` est relu toutes les 400 ms sur le moteur. Les notifications d'état
de VLCKit se perdent, et les tics de temps s'arrêtent en pause : un `isPlaying`
resté à « vrai » faisait rappeler `pause()`, qui « ne fait rien si déjà en
pause » — la lecture ne repartait jamais.

`VLCVideoView` ne gère aucune entrée — les gestes de VLC.app viennent de son
interface, pas du moteur. Ils sont donc réimplémentés ici sur `scrollWheel`,
en distinguant le trackpad (deltas précis) de la molette.

La fin d'un épisode est détectée **à l'horloge**, pas sur l'état du moteur :
VLCKit 3.7 n'émet jamais `.ended` pour ces fichiers, il se gare sur `paused`
à ~180 ms de la durée totale. Attendre cet état revenait à ne jamais terminer
un épisode, donc à ne jamais lancer le suivant. La détection demande donc :
lecture réellement commencée, moteur à l'arrêt, position à moins de 2 secondes
de la fin, et **pas de pause volontaire** — sans quoi une pause sur la dernière
image passerait pour une fin d'épisode.

Un fichier illisible ne peut pas contaminer l'historique : la lecture n'est
comptée que si plus de 3 secondes ont réellement été jouées, et un fichier qui
ne démarre pas au bout de 15 secondes affiche une erreur avec une porte de
sortie « Ouvrir dans VLC ». Sans cette garde, un fichier en échec signale « fin »
instantanément et la file d'attente marque toute une saison comme vue.

**Ouvrir dans VLC** reste disponible partout (menu contextuel, panneau
d'informations) si un fichier résiste au lecteur intégré.

VLCKit 3.7.3 est récupéré par `./fetch-vlckit.sh` (~84 Mo) dans `Frameworks/`,
hors du dépôt, et embarqué dans le bundle par `build.sh` — qui signe le
framework avant l'app, dans cet ordre obligatoire. Le bundle pèse **82 Mo**.
AVPlayer, l'alternative native, est hors-jeu : il ne lit pas le MKV.

## Usage

- **Double-click** a poster, or select it and press **Return**, to play in VLC.
- **Tout lire** (toolbar, top left) queues everything currently shown as one VLC playlist.
- **Right-click** for play / reveal in Finder / re-lookup / copy path.
- The sidebar filters by Films, Séries, Audio, recent additions, unidentified
  files, and one entry per detected series.
- ⌘O choose folder · ⌘R rescan · ⌘⇧R reveal in Finder · ⌘, settings.

## Notes

- Files under 20 MB are skipped by default (samples and trailers). Toggle in Réglages.
- Metadata and cover art are cached in
  `~/Library/Application Support/Biblifilm/`, so relaunches are instant and the
  network is only hit for new files. Both caches can be cleared in Réglages.
- The metadata cache is written every 25 lookups, so quitting during the first
  scan of a large library does not lose the work already done. The final flush
  on quit runs in a **detached** task: a plain `Task` inherits the main actor,
  which `applicationWillTerminate` was blocking on a semaphore, so the flush
  never started and every quit waited out the full two-second timeout (measured
  at 2,11 s) with the cache unwritten.
- Failed lookups are cached too, so the app doesn't retry them on every launch.
  Use **Tout rechercher à nouveau** to force a full refresh.
- **Rechercher les infos à nouveau** (menu contextuel) drops that title's cache
  entry before searching again. It used to go through the cache, which handed
  back the very answer the user was trying to replace.
- A collection numbered by hand ("Rocky I") is searched again without its
  trailing numeral when nothing matches by title: TMDB files the first film as
  "Rocky", and searching "Rocky I" returns two obscure 1976 shorts instead.
  The fallback only fires after the real title fails, so "Star Wars Episode I"
  is left alone.
- The app is ad-hoc signed. It is not sandboxed, so it can read any folder you
  point it at.

## Layout

```
Sources/Biblifilm/
  BiblifilmApp.swift        app entry, menu commands
  Models/MediaItem.swift    file + parse result + resolved metadata
  Models/LibraryEntry.swift grid tiles: a film, or a season of episodes
  Core/
    FilenameParser.swift    release name -> title, season/episode, year
    FolderWatcher.swift     FSEvents watch so new files appear on their own
    WatchStore.swift        resume positions + watched state, persisted
    WatchSync.swift         the same history on every device, through Jellyfin
    MediaServer.swift       Jellyfin client: search, sign-in, streaming
    HomeServer.swift        installs, sets up and removes Jellyfin on this Mac
    PlayerModel.swift       the embedded player: VLCKit engine + progress
  Views/
    PlayerScreen.swift      full-window playback UI + keyboard monitor
    VideoSurface.swift      VLC render target + trackpad gestures
    LibraryScanner.swift    recursive folder walk
    LibraryModel.swift      state, filtering, sorting, lookup orchestration
    ArtworkCache.swift      cover art, memory + disk
    AppSettings.swift       preferences
    VLCLauncher.swift       opens files in VLC
  Metadata/
    MetadataService.swift   provider chain, request coalescing, disk cache
    TMDBProvider.swift      primary (needs key)
    TVmazeProvider.swift    keyless fallback, Wikidata title resolution
  Views/
    LibraryGridView.swift   tile grid, missing-key banner
    EntryCard.swift         one tile (stacked look for seasons)
    SeasonDetailView.swift  season page + episode list
    DetailView.swift        inspector for the selected file
```

## Tests

```bash
./Tests/run-unit.sh        # tests unitaires (parseur, historique, saisons, pistes)
./Tests/E2E/run.sh         # bout en bout : la vraie app, de vrais fichiers, de vraies sorties
./Tests/E2E/run.sh sigterm next_episode   # seulement certains scénarios
```

Les scénarios E2E lancent l'app de debug (fenêtre visible pendant ~3 min) sous
un autre identifiant (`com.biblifilm.e2e`) et avec un dossier de données
temporaire : l'historique et les réglages réels ne sont jamais touchés. Chacun
lit une courte vidéo générée sur place, la quitte d'une façon donnée (⌘Q,
plein écran, pause, Apple Event, SIGTERM, arrêt forcé, fermeture de fenêtre,
Échap, épisode suivant, fin de fichier) et vérifie la position enregistrée.

Vie complète d'un serveur maison avec le vrai Jellyfin (165 Mo téléchargés, port 8096 libre, aucun
Jellyfin installé) : dossier de travail vide, dossier de films, nombre de vidéos attendu.

```bash
BIBLIFILM_HOMESERVER="/tmp/essai|/tmp/films|10" ./Tests/run-unit.sh --filter testFromNothing
```

Balayage de la vraie bibliothèque par le parseur, en lecture seule :

```bash
BIBLIFILM_SWEEP_DIR=~/Downloads/Films ./Tests/run-unit.sh --filter Sweep
```

## Publier une version

```bash
./signing-cert.sh        # une seule fois par Mac : crée le certificat local
./release.sh 1.4.0       # build, tests, commit « Version 1.4.0 », tag, release GitHub
./release.sh 1.4.0 notes.md   # avec des notes écrites à la main
```

La release contient `Biblifilm-<version>-macOS-arm64.zip`. Les apps déjà installées la
trouvent via l'API GitHub et proposent de l'installer (`SelfUpdate.swift`, le même
fichier dans Biblifilm, Biblijeu, Atelier NX et Recomps). Elles n'acceptent qu'une
version signée avec le même certificat que la leur : il faut donc **garder ce
certificat** (« TmzVQS Local Signing », dans le trousseau de session ; à exporter avec sa clé
privée en lieu sûr). Une release signée avec un autre certificat devrait être
réinstallée à la main par chacun.

Les versions Linux et Windows vont dans les mêmes releases, un fichier par
plateforme : `<App>-<version>-macOS-arm64.zip`, `<App>-<version>-linux-x86_64.AppImage`,
`<App>-<version>-windows-x64.zip`. Chaque version suit sa propre numérotation et sa
mise à jour intégrée ne prend que son fichier, dans la release la plus récente qui en
contient un. Le code Linux est sur la branche `linux` (dossier `linux/`), le code
Windows sur la branche `windows` (dossier `windows/`, `./build-windows.sh` fait le zip).
