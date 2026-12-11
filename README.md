# YTMACE

An open-source YouTube Music enhancement for iOS, from the maker of [YTKACE](https://github.com/itzzace/ytkace).

News, test builds and giveaways: [Telegram](https://t.me/ytkace)

> YTMACE is in early development.

## Features

| Area | Included |
|---|---|
| Downloads | Songs, albums and playlists without Premium, saved to a Downloads tab in your Library |
| Ad blocking | Ads between songs, feed ads and Premium prompts |
| Playback | Background play, speed, sleep timer, seek buttons, hold to seek and a fix for streams that fail to play |
| SponsorBlock | Skip the non-music parts of music videos |
| Return YouTube Dislike | Dislike counts on every song |
| Interface | OLED, Liquid Glass, tab bar editing and menu cleanup |
| Settings | YTMACE in the account menu, searchable settings, backup and restore, and 17 languages |

## Compatibility

- **iOS:** 17.0 and newer
- **Architecture:** arm64
- **YouTube Music:** 9.49
- **YTMACE:** 0.1.0

## Install

**Sideloaded.** Download the IPA from the [latest release](https://github.com/itzzace/ytmace/releases/latest) and install it with TrollStore, AltStore, SideStore or LiveContainer.

## Build

Fork the repository, enable Actions, open the **IPA** workflow and provide a direct link to a decrypted YouTube Music IPA you are legally allowed to use. The completed workflow provides the injected IPA as an artifact. The **Deb** workflow builds the tweak package.

## Settings

Tap your avatar in YouTube Music and choose YTMACE.

## Privacy

YTMACE has no activation service, analytics, telemetry or updater.

## Contributing

Contributions are welcome — issues and pull requests both help.

For bug reports, include your device, iOS version and YouTube version.

For pull requests, keep each one focused on a single change and match the
surrounding style. Two things worth knowing:

- Hooks are installed by name through the helpers in `Tweak/Runtime/Hooking.h`,
  not a hooking framework, so a missing class or selector fails quietly instead
  of crashing on older YouTube versions.
- New user-facing strings go through `YTMACELocalized` and belong in
  `Resources/YTMACE.bundle/en.lproj/Localizable.strings`. Translations for the
  other 16 languages can follow separately.

Build instructions are above.

## Donate

If YTMACE is useful to you, you can support it on [Ko-fi](https://ko-fi.com/itzzace) or with crypto:

- **BTC:** `bc1q6ahl2mghgq34r3w26yhwevsza0vl8436gugxke`
- **LTC:** `LYQ2ivZ52d2zAsm896MwWEkPEi15WwprS4`

## License

YTMACE source is available under the [MIT License](LICENSE). See [Third-Party Notices](THIRD_PARTY_NOTICES.md) for components and services with separate terms.
