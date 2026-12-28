# Using Native Notch

[Back to the README](../README.md)

## Installation

On the [latest release](https://github.com/0xcniaso/NativeNotch/releases/latest) page, scroll to **Assets**. You only need the **.dmg** file. For version 1.0.0, that’s `NativeNotch-1.0.0-arm64.dmg`.

Open the disk image and drag **Native Notch** to **Applications**. You can then eject the disk image.

The **Source code** archives (.zip and .tar.gz) contain the code for [building the app yourself](../README.md#build-from-source). **SHA256SUMS** is optional. To check the download, save it next to the disk image and run `shasum -a 256 -c SHA256SUMS` in that folder.

## First launch

Open Native Notch from **Applications**. The download is signed ad hoc and hasn’t been notarized by Apple. If macOS can’t verify the developer, you can [build from source](../README.md) instead.

If you trust the download, try opening it once, then go to **System Settings → Privacy & Security**. Under **Security**, find Native Notch, choose **Open Anyway** and authenticate if prompted. The option is available for about an hour after the blocked attempt.

If macOS reports malware or a damaged app, stop and check the download. See [Apple’s guide to opening an app from an unidentified developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unidentified-developer-mh40616/mac).

## Using the player

Click the notch to open the controls. Press **Esc** or click outside to close the panel.

Clicking the artwork closes the panel and brings the player app forward. In a browser, it won’t switch tabs.

Use **Tab** and **Shift-Tab** to move between controls. Press **Space** or **Return** to activate a focused button.

When seeking is available, click or drag on the timeline. With the timeline focused, the left and right arrow keys move five seconds at a time. VoiceOver’s increment and decrement actions use the same step.

## When the notch appears

The compact view hides when you pause or bring the player to the front. The panel also hides when it detects full screen or Mission Control.

In Safari and Chrome, the compact view can stay visible when you switch tabs. Native Notch compares the active tab’s title with the media title. Similar titles or missing Automation access can make this unreliable.

Reduce Motion hides the spectrum and stops scrolling text. Reduce Transparency replaces glass with a solid background. Increase Contrast makes the controls and panel edge more visible.

## External displays

Native Notch stays on the built-in display, even when an external monitor is your main display. Going full screen on another monitor won’t hide the panel by itself. The usual foreground player rules still apply.

When the built-in display is inactive, Native Notch hides the panel and stops monitoring playback and audio. It resumes automatically when the display returns. Your media keeps playing independently.

## Settings

Right-click or Control-click the notch and choose **Settings…**. You can also press **Command-Comma** while the player has keyboard focus. To quit, choose **Quit** from the notch menu. There’s no menu bar icon.

Turn on **Open at Login** to start Native Notch when you sign in. If macOS needs approval, choose **Open Login Items…** and enable Native Notch in System Settings.

## Updates

Updates are manual. Native Notch never checks for updates in the background.

Right-click the notch and choose **Settings…**. Under **About**, you’ll see your installed version. Choose **View Releases…** to open the latest release on GitHub in your browser.

If GitHub shows a newer version, download the **.dmg** file under **Assets**. Right-click the notch and choose **Quit**.

Open the disk image, drag **Native Notch** to **Applications** and choose **Replace**. Eject the disk image, reopen Native Notch from **Applications** and check the version under **About**.

## Privacy and permissions

Both permissions are optional. To review them, right-click the notch and choose **Settings…**.

Native Notch and its helper make no network requests and collect no telemetry. The player supplies the artwork through macOS.

### System Audio Recording

macOS asks for audio access the first time Native Notch needs to display the spectrum during playback. If you decline or use Reduce Motion, the spectrum stays hidden.

Native Notch measures six frequency bands in memory. It never saves audio, uses the microphone or records your screen. A browser can mix audio from several tabs.

To change access, choose **Open Settings…** next to **System Audio Recording**. In the **Screen & System Audio Recording** pane, scroll to **System Audio Recording Only** and toggle **Native Notch**. Screen recording access isn’t needed.

### Automation

Native Notch uses Automation for extra controls in Music and Spotify. In Safari and Google Chrome, it compares the active tab’s title with the media title to decide when to hide the compact player. It doesn’t read URLs, page contents or history.

When you open the controls in the notch, macOS may ask for access to the current player or browser. Each app has its own permission.

Only running apps from that list appear under **Automation**. If one is missing, open it first. Choose **Allow** next to its name to bring up the macOS prompt before you play anything.

Once you’ve answered, **On** or **Off** shows your choice. To change it, choose **Open Settings…** next to **Automation**, expand **Native Notch** and toggle the app.

## Player support

A player needs to share a title or station name with macOS. Sound alone won’t make the controls appear. If several apps are playing, macOS may select a paused player.

**Apple Music** can show a Favorites star and cycle through Repeat Off, All and One.

**Spotify** exposes Repeat as on or off, so Native Notch can’t select Repeat One. Shuffle and Repeat disappear during recognized ads and when neither Previous nor Next is available. Some ads look like regular tracks to macOS.

**YouTube and other websites** choose which playback commands to share. In Safari and Chrome, unavailable Previous and Next buttons stay visible but dimmed, even in playlists.

## Live broadcasts and track badges

**LIVE** replaces the timeline for live streams and radio stations without a track duration. Stations that report individual song lengths can show the usual progress bar.

For live broadcasts in Music, Native Notch uses Stop when available. Other players may offer Pause.

![Apple Music 1 showing MSG (feat. SZA) by Don Toliver during a live broadcast](media/radio-track.png)

**E** appears when the player flags explicit content. **Lossless** appears when macOS reports ALAC or FLAC, or when Music identifies the matching local track as Apple Lossless. The badge describes the source. Your headphones may receive a different format.

## Why two private frameworks?

**MediaRemote** provides playback details and artwork across apps and browsers. Spotify’s scripting interface only provides a cover URL, which would require a download.

If the MediaRemote helper is unavailable, Native Notch can use Apple events for Music and Spotify with Automation access. Browser playback and Spotify artwork depend on MediaRemote.

**SkyLight** keeps the panel aligned with the camera when you switch desktops. If attachment fails, Native Notch uses AppKit and the panel may move with the desktop.

Both frameworks are private and enabled by default. A macOS update could break either integration.

## Local builds and signing

Run `./build.sh` with Xcode 26 or later selected. The script strips debug paths and signs both binaries ad hoc. The main app uses Hardened Runtime.

The MediaRemote helper runs without Hardened Runtime and uses the signing identifier `com.apple.nativenotch.mediahelper`. Without the `com.apple.` prefix, MediaRemote returned no playback details in testing. Apple hasn’t signed either binary.

To test window placement without SkyLight, quit Native Notch and run this from the project folder.

```sh
open "build/Native Notch.app" --args --no-skylight
```

To disable both private frameworks, quit the app and use Apple events alone.

```sh
open "build/Native Notch.app" --args --apple-events-only
```

Each option applies to one launch. For a debug build, run `CONFIGURATION=debug ./build.sh`.

[Third-party notices](../NOTICE.md)
