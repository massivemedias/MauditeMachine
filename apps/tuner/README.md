# Tuner by Maudite Machine

Lecteur macOS natif (SwiftUI + VLCKit) : audio et vidéo tous formats, waveform en barres, playlists, radios internet, Spotify / YouTube / Bandcamp en vues web.

- `fetch_vlckit.sh` télécharge VLCKit 3.x (macOS) dans `vendor/`
- `build.sh` compile `build/Tuner.app` (arm64 + x86_64 si VLCKit le permet), icône, signature ad hoc
- `update.sh` installe la dernière release `tuner-latest` dans /Applications

Données : `~/Library/Application Support/Tuner/library.json`
