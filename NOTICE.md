# Third-party notices

## Ilhota

Native Notch adapts parts of [Ilhota by Pedro Giroldo](https://github.com/pedrogiroldo/ilhota/tree/81a3db0cca2cb2f60716daa74a3443542f390627/Sources/Ilhota) under the GNU GPL v3. Changes made on 2026-12-26 include the camera geometry, gestures, animations, track transitions, artwork colors, playback model, English interface and accessibility support.

The MediaRemote bindings adapt [IlhotaMediaHelper](https://github.com/pedrogiroldo/ilhota/blob/81a3db0cca2cb2f60716daa74a3443542f390627/Sources/IlhotaMediaHelper/main.swift). The helper adds source checks and typed messages. The app falls back to Apple events. For MediaRemote compatibility, the build signs the helper ad hoc as `com.apple.nativenotch.mediahelper`.

The spectrum draws on [LiveSpectrum.swift](https://github.com/pedrogiroldo/ilhota/blob/81a3db0cca2cb2f60716daa74a3443542f390627/Sources/Ilhota/LiveSpectrum.swift). Native Notch limits capture to the player’s audio processes and measures six frequency bands.

## SketchyBar

[SketchyBar’s window implementation](https://github.com/FelixKratz/SketchyBar/blob/26723d147768ef5efcd3b23f1e2c7e91307c7bbc/src/window.c#L93-L117) inspired the way Native Notch anchors its panel across desktops.

[Native Notch license · GPL-3.0-only](LICENSE)
