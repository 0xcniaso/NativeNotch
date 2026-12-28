<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/icon-dark.png">
  <img src="docs/media/icon.png" width="88" height="88" alt="">
</picture>

# Native Notch

I wanted playback controls in my MacBook’s notch. Some of the apps I tried cost money, and none felt quite like macOS to me. So I made my own and put the source here.

I took cues from the Dynamic Island on my iPhone and the Music mini player on my Mac. I used SwiftUI, AppKit and [Liquid Glass](https://developer.apple.com/design/human-interface-guidelines/materials/), with Apple’s [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) as a reference.

<a href="docs/media/player.mp4">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/expanded.png">
    <img src="docs/media/player.webp" alt="Native Notch expands to show SIRENS by Travis Scott and the playback controls, then folds back into the menu bar.">
  </picture>
</a>

[Watch the video](docs/media/player.mp4)

## How it works

Native Notch follows the player macOS selects. It works with songs, podcasts, movies, TV shows and live streams when the app or browser shares playback details.

![Album artwork and a live audio spectrum on either side of the camera](docs/media/compact.png)

Click the notch to open the controls. Click the artwork to return to the player, or press **Esc** to close the panel.

For live streams and radio stations without a track duration, **LIVE** replaces the timeline. The controls depend on the player.

<p>
  <img src="docs/media/radio-live.png" width="49%" alt="Apple Music 1 live with a Stop button">
  <img src="docs/media/radio-country.png" width="49%" alt="Apple Music Country live with a Stop button">
</p>

## Installation

You’ll need an Apple silicon MacBook with a physical notch and **macOS 26 or later**. I’ve tested it on macOS 26 and 27. MacBooks with Dynamic Island aren’t supported.

Open the [latest release](https://github.com/0xcniaso/NativeNotch/releases/latest) and download the **.dmg** file under **Assets**. Open it and drag **Native Notch** to **Applications**.

Launch Native Notch, then right-click the notch and choose **Settings…** to manage permissions, turn on **Open at Login** or [check for updates](docs/guide.md#updates).

I sign the app ad hoc. Apple hasn’t notarized it. If macOS blocks the first launch, use **Open Anyway** in **System Settings → Privacy & Security** only if you trust the download. You can also [build it yourself](#build-from-source).

## Privacy and permissions

Native Notch sends no telemetry and makes no network requests. Titles and artwork come from the player through macOS. The app never downloads covers.

Both permissions are optional.

macOS asks for **System Audio Recording** when the spectrum first needs access to the player’s audio. Native Notch processes it in memory and never saves it.

**Automation** adds controls in Music and Spotify and lets Native Notch check the active tab’s title in Safari and Chrome. When you open the controls, macOS may ask for access to that app.

Two private Apple frameworks make this work. MediaRemote supplies playback details and SkyLight keeps the notch in place as you switch desktops. A macOS update could break either one.

[Change permissions](docs/guide.md#privacy-and-permissions) · [Player support](docs/guide.md#player-support)

## Build from source

Native Notch is free and open source. To build it, you need Xcode 26 or later. No Apple account or third-party packages required.

Run these commands from the project folder.

```sh
./build.sh
open "build/Native Notch.app"
```

Feel free to open an issue or send a pull request. I work on this in my spare time.

[GPL-3.0-only](LICENSE) · [Third-party notices](NOTICE.md)
