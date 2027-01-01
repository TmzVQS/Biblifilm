# Biblifilm pour iPad et iPhone

**Vos films et vos séries, bien rangés, sur l'iPad et l'iPhone.** Affiches, résumés, saisons, et la lecture reprise là où vous l'aviez laissée, même sur un autre appareil (iOS et iPadOS 17 ou plus récent).

<p align="center"><img src="docs/1-bibliotheque.png" width="760" alt="La bibliothèque sur iPad"></p>
<table align="center"><tr>
<td align="center"><img src="docs/4-iphone.png" width="190" alt="La bibliothèque sur iPhone"><br><sub>Sur iPhone</sub></td>
<td align="center"><img src="docs/5-iphone-saison.png" width="190" alt="Une saison sur iPhone"><br><sub>Une saison</sub></td>
<td align="center"><img src="docs/3-portrait.png" width="285" alt="L'iPad en portrait"><br><sub>iPad en portrait</sub></td>
</tr></table>
<p align="center"><img src="docs/2-saison.png" width="620" alt="Une saison et la fiche d'un épisode sur iPad"><br><sub>Une saison et la fiche d'un épisode</sub></p>
<p align="center"><sub>Bibliothèque de démonstration : films, séries et affiches fictifs.</sub></p>

## Ce que fait Biblifilm

- **Films sur l'iPad** : copiés dans Fichiers › Sur mon iPad › Biblifilm, sur une clé ou un disque USB.
- **Par le Wi-Fi** : depuis un serveur **Jellyfin** (trouvé tout seul sur le réseau), en fichier d'origine ou adapté au débit ; Biblifilm baisse la qualité tout seul si le Wi-Fi faiblit. Ou depuis un partage de fichiers (SMB) d'un NAS ou d'un ordinateur.
- **Tout est rangé** : jaquettes et résumés TMDB, séries rangées par saison, sagas, reprise là où vous vous étiez arrêté, pistes audio et sous-titres, aperçu en glissant dans la barre de lecture.
- **Hors de la maison** : avec [Tailscale](https://tailscale.com/download) (gratuit) activé sur l'appareil et sur le Mac qui a les films, vos films vous suivent partout. Aucune adresse à taper : elle arrive toute seule de Biblifilm sur Mac, et le passage entre la maison et l'extérieur est automatique.
- **Reprise entre appareils** : connecté au même compte Jellyfin que Biblifilm sur Mac, l'iPad ou l'iPhone reprend films et séries là où l'autre appareil les a laissés, et inversement (Réglages › Serveur Jellyfin). Pas encore de serveur ? [Biblifilm sur Mac](../../tree/main#mon-serveur-maison) en installe un tout seul.
- **Letterboxd** : le bouton **Noter sur Letterboxd** de la fiche ouvre la page du film dans l'app, pour noter et commenter. **Autre film…** permet de choisir le bon titre.
- **Supprimer un film** : appui long sur l'affiche, ou bouton **Supprimer** de la fiche. Sur l'appareil, ou directement sur le disque du serveur, même hors de la maison (définitif : le serveur n'a pas de corbeille).
- **Toutes les tailles** : plein écran, Split View, Stage Manager, portrait ou paysage.

Lecteur : VLC (MobileVLCKit), qui lit à peu près tout (MKV, HEVC, AVI…).

## Regarder dehors, en trois étapes

<img src="docs/6-hors-maison.png" width="300" align="right" alt="Réglages : l'adresse reçue et le bouton Tester">

1. Installez Tailscale sur le Mac qui a les films et sur cet appareil, avec le même compte.
2. Ouvrez Biblifilm une fois à la maison : l'adresse arrive dans **Réglages › Serveur Jellyfin › Hors de la maison**.
3. Dehors, activez Tailscale et lancez votre film.

Rien n'est ouvert sur Internet. Un iPhone n'accepte qu'un VPN à la fois. Si l'image se fige, choisissez une qualité plus basse : tout dépend de la vitesse d'envoi de votre connexion à la maison.

<br clear="right">

## Installer

Le fichier `.ipa` n'est **pas signé** : il ne contient aucun compte Apple. Pour l'installer, signez-le avec **votre** compte Apple (un compte gratuit suffit) :

- **[Mac Wi-Fi Signer](https://github.com/TmzVQS/MacWiFiSigner)** (Mac) : glissez le `.ipa` dans la fenêtre. Il le signe et le réinstalle tout seul par le Wi-Fi avant la fin des 7 jours d'un compte gratuit.
- ou AltStore, Sideloadly…

L'appareil doit avoir le **mode développeur** activé (Réglages › Confidentialité et sécurité).

Fichier : [`Biblifilm-iPad.ipa`](https://github.com/TmzVQS/Biblifilm/releases/latest/download/Biblifilm-iPad.ipa), dans la [dernière version](https://github.com/TmzVQS/Biblifilm/releases/latest) — version 1.4.1. La version Mac, Windows et Linux est sur la branche [`main`](../../tree/main).

## Gestes

| Geste | Effet |
| --- | --- |
| Un toucher | Affiche ou cache les commandes |
| Double toucher à gauche ou à droite | Recule ou avance de 10 s |
| Double toucher au milieu ou pincer | Remplit l'écran ou montre l'image entière |
| Glisser sur la barre | Avance ou recule, avec un aperçu de l'image |

On choisit l'audio et les sous-titres dans les menus. L'épisode suivant démarre tout seul. La position est retenue.

Avec un clavier : espace pour pause, flèches, Échap, B, V, F.

## Construire

```sh
./fetch-vlckit.sh        # télécharge MobileVLCKit, hors du dépôt
xcodegen                 # régénère Biblifilm.xcodeproj après un ajout de fichier
```

Votre équipe Apple va dans `local.xcconfig`, qui n'est jamais versionné : `DEVELOPMENT_TEAM = …`.

L'app est signée et installée sur l'iPad par le Wi-Fi par **Mac Wi-Fi Signer**, en configuration Release. Avec un compte gratuit, la signature dure 7 jours ; Mac Wi-Fi Signer la refait avant qu'elle n'expire.

## Tests

```sh
xcodebuild -project Biblifilm.xcodeproj -scheme Biblifilm \
  -destination 'platform=iOS Simulator,name=iPad Air 11-inch (M4)' test
```

Variables optionnelles, préfixées par `TEST_RUNNER_` pour le simulateur :

- `BIBLIFILM_JELLYFIN="adresse|utilisateur|mot de passe|chemin d'un film"`
- `BIBLIFILM_JELLYFIN_TOKEN="adresse|id utilisateur|jeton"`
- `BIBLIFILM_JELLYFIN_MIN` : nombre de films attendu sur le serveur
- `BIBLIFILM_SWEEP_DIR` : un dossier de films à analyser

En Debug, `Core/TestHarness.swift` pilote l'app par ses arguments de lancement. Il lance la lecture d'un film (`-bfTest joue:<titre>`), d'une série (`serie:`) ou un aperçu (`apercu:`), puis écrit chaque étape sur la console, en lignes « BFTEST … ».

## Licence

[GPL-3.0](LICENSE), comme le reste du dépôt.
