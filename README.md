# Tartane

Le synthé **Felucca** (firmware libre du M-VAVE FM-1) en app macOS native : quatre pistes, treize moteurs, séquenceur, effets. Sœur d'[Hortator pour Mac](https://github.com/obareau/hortator-mac).

![Tartane, page SEQ](docs/tartane.png)

**Portage non officiel.** Sans lien avec Hügelton Instruments ni M-VAVE. « Felucca » est le nom de leurs firmwares officiels : cette app en porte donc un autre.

## Installer

macOS 12.3 ou plus récent. Télécharger le zip de la [dernière version](https://github.com/obareau/tartane/releases/latest) et glisser **Tartane.app** dans Applications.

L'app n'est pas notarisée par Apple : macOS bloque la première ouverture. L'ouvrir une fois, puis Réglages Système → Confidentialité et sécurité → **Ouvrir quand même**. Sous macOS 12 à 14, clic droit → **Ouvrir** suffit.

## Ce qu'elle fait

- **Le vrai firmware**, Felucca v1.8.6, compilé tel quel : mêmes sons, mêmes pages, même écran. Son mode d'emploi est celui de [Felucca](https://github.com/hugelton/Felucca/wiki).
- **La façade** : boutons, molettes et 27 touches, à la souris ou au clavier (AZERTY, repères affichés). En haut à droite, les quatre pistes et leur moteur ; un clic en choisit une.
- **Clic droit** sur un bouton : il reste enfoncé. C'est le « HOLD » de la machine (HOME tenu ouvre le menu, GLO tenu les mutes…).
- **MIDI** : entrée et sortie, avec un port « Tartane » toujours ouvert pour Logic et les autres. Chaque piste joue et reçoit sur son canal (1 à 4 d'origine). Horloge externe : MIDI > Suivre l'horloge.
- **Mémoire** : la musique en cours est gardée en quittant et reprise à l'ouverture. Projets A à D : ⌘S, ou Machine > Enregistrer dans.
- **Prises** : WAV 24 bits, 44,1 kHz, dans `~/Musique/Tartane`. En mode PISTES, une piste par fichier plus les effets.

## À savoir

- Les notes des séquenceurs partent en MIDI depuis l'app ; la machine d'origine n'envoie que son clavier. Il n'y a pas d'horloge en sortie.
- Le clic du métronome est dans le mix, pas dans les pistes séparées. Les effets de scène vont dans `5 EFFETS`.
- Les pistes sont prises avant le limiteur et la saturation douce du mix.
- La machine n'enregistre pas un projet pendant la lecture : son écran le dit.
- Avec MENU > RESTORE LAST coupé, la musique en cours n'est pas reprise ; l'app prévient avant de quitter.

## Construire

macOS 12.3 ou plus, Command Line Tools (Xcode inutile).

```bash
bash build_app.sh --install
```

Vérifications, sans son et dans des dossiers temporaires :

```bash
B=build/Tartane.app/Contents/MacOS/Tartane
$B --selftest; $B --selftest-memoire tout; $B --selftest-prises; $B --selftest-midi
```

`scripts/maj_amont.sh v1.8.6` recopie Felucca et refabrique ses tables. `Sources/CTartane/upstream/` n'est jamais modifié : tout passe par `engine.c`.

## Licences

GPL v3 ([LICENSE](LICENSE)), comme Felucca de Leo Kuroshita (Hügelton Instruments). Ses moteurs, polices et bibliothèques gardent leurs licences : [LICENSING](Sources/CTartane/upstream/LICENSING.md), [CREDITS](Sources/CTartane/upstream/CREDITS.md). Façade, pont et app Mac : Robōtariis. Sans garantie.
