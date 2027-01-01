# Biblifilm

**Vos films et vos séries, bien rangés, sur Mac, iPad et iPhone.** Biblifilm parcourt vos dossiers, reconnaît chaque fichier, trouve l'affiche et le résumé, puis lit le film dans l'app. À la maison, ou dehors.

<p align="center"><img src="docs/capture.png" width="800" alt="La bibliothèque sur Mac"></p>
<table align="center"><tr>
<td align="center"><img src="docs/ipad.png" width="520" alt="La bibliothèque sur iPad"><br><sub>Sur iPad</sub></td>
<td align="center"><img src="docs/iphone.png" width="170" alt="La bibliothèque sur iPhone"><br><sub>Sur iPhone</sub></td>
<td align="center"><img src="docs/iphone-saison.png" width="170" alt="Une saison sur iPhone"><br><sub>Une saison</sub></td>
</tr></table>
<p align="center"><sub>Bibliothèque de démonstration : films, séries et affiches fictifs.</sub></p>

## Ce que fait Biblifilm

- **Range tout seul** : affiches, résumés, genres et notes sont trouvés en ligne. Les épisodes sont réunis par saison, les films d'une même histoire par saga.
- **Lit presque tout** : le moteur de VLC est intégré (MKV, HEVC, AVI…), avec le choix de la langue et des sous-titres.
- **Reprend où vous en étiez** : la section « Reprendre » et les épisodes vus suivent d'un appareil à l'autre.
- **Note vos films sur Letterboxd** : le bouton **Noter sur Letterboxd** ouvre la page du film dans l'app. Connectez-vous une fois, puis notez et commentez. Ce n'est pas le bon film ? **Autre film…** propose les autres titres.
- **Fait le ménage** : supprimez un film d'un clic droit, même depuis un autre appareil, et rangez les images et `.nfo` que Jellyfin laisse à côté des films.
- **Installe votre serveur** : en quelques clics, un Mac partage ses films avec l'iPad, l'iPhone et les autres Mac.
- **Vous suit dehors** : avec Tailscale activé, vos films restent accessibles loin de la maison, sans adresse à taper.
- **S'adapte à la connexion** : si le réseau faiblit, la qualité baisse toute seule au lieu de couper le film.
- **Respecte vos fichiers** : ils restent chez vous. Aucun compte Biblifilm, aucune publicité, aucun suivi.

## Télécharger

| Appareil | Fichier | Il faut |
|---|---|---|
| **Mac** | [Dernière version](https://github.com/TmzVQS/Biblifilm/releases/latest) : `Biblifilm-…-macOS-arm64.zip` | macOS 14 ou plus récent, puce Apple |
| **iPad et iPhone** | [Biblifilm-iPad.ipa](https://github.com/TmzVQS/Biblifilm/releases/latest/download/Biblifilm-iPad.ipa) | iOS ou iPadOS 17 ou plus récent, et un outil de signature comme [Mac Wi-Fi Signer](https://github.com/TmzVQS/MacWiFiSigner) |
| **Windows et Linux** | [Toutes les versions](https://github.com/TmzVQS/Biblifilm/releases) | [Voir plus bas](#windows-et-linux) |

**Sur Mac** : décompressez, glissez Biblifilm.app dans Applications. Au premier lancement, autorisez-la dans **Réglages Système → Confidentialité et sécurité → Ouvrir quand même** (l'app n'est pas notarisée par Apple). Ensuite, elle propose elle-même ses mises à jour.

**Sur iPad et iPhone** : le code, les captures et les gestes sont sur la branche [`ipadOS`](https://github.com/TmzVQS/Biblifilm/tree/ipadOS).

## Premiers pas

1. Cliquez sur **Choisir un dossier…**, en bas à gauche, et montrez où sont vos films. Vous pouvez en ajouter plusieurs, y compris sur un NAS (⌘K).
2. Pour identifier les films, ouvrez **Réglages → Métadonnées** et collez une clé TMDB, [gratuite](https://www.themoviedb.org/settings/api). Sans clé, seules les séries sont reconnues.
3. Double-cliquez sur une affiche. C'est parti.

Un film ajouté au dossier apparaît tout seul. Une erreur d'affiche ? Sélectionnez le film, puis **Corriger**.

## Mon serveur maison

Pour voir ses films sur l'iPad, l'iPhone ou un autre Mac, il faut un petit serveur chez soi. Biblifilm
l'installe et le règle tout seul, sans rien connaître au sujet :

1. Au premier lancement, cliquez sur **Créer mon serveur maison** (ou, plus tard, **Réglages → Serveur**).
2. Choisissez un nom, un mot de passe et les dossiers à partager.
3. Patientez quelques minutes. La fenêtre donne ensuite l'adresse à entrer sur les autres appareils, et propose de regarder aussi hors de la maison.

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

<p align="center"><img src="docs/hors-maison.png" width="540" alt="Réglages : le Mac est prêt pour l'accès hors de la maison"></p>

1. Sur le Mac qui a les films : **Réglages → Serveur → Installer Tailscale sur ce Mac**. Biblifilm le télécharge sur le site officiel, le vérifie et l'ouvre ; il vous reste à accepter ce que macOS demande et à vous connecter. S'il est déjà là, Biblifilm vous le dit.
   Installez aussi [Tailscale](https://tailscale.com/download) (gratuit) sur vos autres appareils, avec le même compte.
2. Ouvrez Biblifilm une fois à la maison sur chaque appareil.
3. Dehors, activez Tailscale et lancez votre film.

Aucune adresse à taper : le Mac laisse la sienne dans votre compte Jellyfin, les autres Biblifilm la reçoivent, puis passent tout seuls du réseau de la maison à Tailscale, et inversement. Rien n'est ouvert sur Internet et la box ne change pas. Avant d'envoyer quoi que ce soit, Biblifilm vérifie que c'est bien votre serveur qui répond.

Bon à savoir : la qualité dépend de la vitesse d'envoi de votre connexion à la maison, et un iPhone n'accepte qu'un VPN à la fois. Le bouton **Tester** est dans **Réglages → Serveur**.

## Reprendre sur un autre appareil

Les Biblifilm pour Mac, iPad et iPhone connectés au même compte **Jellyfin** (**Réglages → Serveur**)
partagent leur historique : un épisode laissé sur un Mac se reprend au même endroit sur un autre, et les
épisodes vus le sont partout. L'échange se fait au lancement, au retour dans l'app, à la pause et à la
fermeture ; sans serveur, l'historique reste sur l'appareil et part au retour de la connexion. Si deux
appareils ont avancé chacun de leur côté, le visionnage le plus récent l'emporte. Seuls les films présents
dans une médiathèque du serveur sont concernés. Un interrupteur permet de s'en passer.

Les versions Windows et Linux ne se connectent pas encore à Jellyfin.

## Windows et Linux

Biblifilm existe aussi pour Windows et pour Linux : des applications natives en Rust ([egui](https://github.com/emilk/egui)), avec la même bibliothèque, les mêmes réglages et la même mise à jour intégrée. Les fichiers sont dans les mêmes [releases](https://github.com/TmzVQS/Biblifilm/releases) que la version Mac, un par plateforme.

- **Windows 10 ou 11 (64 bits)** : téléchargez `Biblifilm-<version>-windows-x64.zip`, décompressez-le où vous voulez et lancez `Biblifilm.exe`. Rien à installer. Au premier lancement, SmartScreen peut bloquer l'app (elle n'est pas signée) : **Informations complémentaires** → **Exécuter quand même**. La vidéo est lue dans la fenêtre par **libVLC**, comme sur Mac avec VLCKit : VLC est inclus dans le zip, rien à installer. Le code est sur la branche [`windows`](https://github.com/TmzVQS/Biblifilm/tree/windows/windows).
- **Linux x86_64** : téléchargez `Biblifilm-<version>-linux-x86_64.AppImage`, rendez-le exécutable (`chmod +x`) et lancez-le. La vidéo est lue dans la fenêtre par libmpv, inclus dans l'AppImage. Le code est sur la branche [`linux`](https://github.com/TmzVQS/Biblifilm/tree/linux/linux).

## Pour aller plus loin

Raccourcis, NAS, sagas, noms de fichiers reconnus, construction depuis le code, tests et publication : [le guide détaillé](docs/GUIDE.md).

## Licence

[GPL-3.0](LICENSE)
