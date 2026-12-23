# Biblifilm pour iPad

Biblifilm, la bibliothèque de films et de séries du Mac, sur iPad. Elle lit avec le moteur de VLC (MobileVLCKit), donc à peu près tous les formats : MKV, HEVC 10 bits, 4K, plusieurs pistes audio, sous-titres.

Dépôt privé. La version Mac est publique, dans TmzVQS/Biblifilm.

## Où l'app trouve les films

- **Sur l'iPad** : le dossier « Sur mon iPad › Biblifilm » de l'app Fichiers. On peut y copier les films depuis le Finder du Mac, l'iPad étant branché. Ce dossier est toujours dans la bibliothèque.
- **Un dossier choisi** (clé USB, disque, iCloud Drive) : Réglages › Ajouter un dossier. L'app retient l'accès au dossier.
- **Par le Wi-Fi, serveur Jellyfin** : Réglages › Serveur Jellyfin. Le serveur est cherché tout seul sur le réseau. Le film est lu tel quel, ou réencodé par le serveur si on choisit une qualité.
- **Par le Wi-Fi, partage SMB** (NAS, Mac, PC) : Réglages › NAS ou ordinateur. Le mot de passe va dans le trousseau, jamais dans l'adresse.

Quand un même film est vu par plusieurs chemins, il n'apparaît qu'une fois. L'app prend d'abord la copie de l'iPad, puis le partage, puis le serveur.

## Lecture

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

L'équipe Apple va dans `local.xcconfig`, qui n'est jamais versionné : `DEVELOPMENT_TEAM = …`.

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
