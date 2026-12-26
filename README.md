# Biblifilm pour iPad

Biblifilm, la vidéothèque façon Netflix, sur iPad (iPadOS 17 ou plus récent).

<p align="center">
<img src="docs/1-bibliotheque.png" width="420" alt="Bibliothèque">
<img src="docs/2-saison.png" width="420" alt="Saison et fiche d'un épisode">
</p>
<p align="center"><img src="docs/3-portrait.png" width="260" alt="En portrait"></p>

- **Films sur l'iPad** : copiés dans Fichiers › Sur mon iPad › Biblifilm, sur une clé ou un disque USB.
- **Par le Wi-Fi** : depuis un serveur **Jellyfin** (trouvé tout seul sur le réseau), en fichier d'origine ou adapté au débit ; Biblifilm baisse la qualité tout seul si le Wi-Fi faiblit. Ou depuis un partage de fichiers (SMB) d'un NAS ou d'un ordinateur.
- Jaquettes et résumés TMDB, séries rangées par saison, sagas, reprise là où vous vous étiez arrêté, pistes audio et sous-titres, aperçu en glissant dans la barre de lecture.
- S'adapte à toutes les tailles : plein écran, Split View, Stage Manager, portrait ou paysage.

Lecteur : VLC (MobileVLCKit), qui lit à peu près tout (MKV, HEVC, AVI…).

## Installer

Le fichier `.ipa` n'est **pas signé** : il ne contient aucun compte Apple. Pour l'installer, signez-le avec **votre** compte Apple (un compte gratuit suffit) :

- **[Mac Wi-Fi Signer](https://github.com/TmzVQS/MacWiFiSigner)** (Mac) : glissez le `.ipa` dans la fenêtre. Il le signe et le réinstalle tout seul par le Wi-Fi avant la fin des 7 jours d'un compte gratuit.
- ou AltStore, Sideloadly…

L'appareil doit avoir le **mode développeur** activé (Réglages › Confidentialité et sécurité).

Fichier : [`Biblifilm-iPad.ipa`](Biblifilm-iPad.ipa) — version 1.0.1 (son rétabli). La version Mac, Windows et Linux est sur la branche [`main`](../../tree/main).
