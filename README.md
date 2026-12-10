<div align="center">

<img src="docs/banner.png" alt="Bluebox: movies and TV from your own sources, on iPhone, iPad and Mac">

<br><br>

<a href="https://bcyayay14.github.io/bluebox/add.html?to=altstore"><img src="https://img.shields.io/badge/Add_to_AltStore-3D7AFF?style=for-the-badge&logo=appstore&logoColor=white" alt="Add to AltStore"></a>
&nbsp;
<a href="#iphone-and-ipad"><img src="https://img.shields.io/badge/Add_to_FlareStore-1C1C1E?style=for-the-badge&logo=appstore&logoColor=white" alt="Add to FlareStore"></a>
&nbsp;
<a href="https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox-mac.dmg"><img src="https://img.shields.io/badge/Download_for_Mac-1C1C1E?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac"></a>

<sub><a href="https://github.com/BCYAYAY14/bluebox/releases/latest">Latest release</a> · iOS 18 and later · Apple silicon Macs · <a href="#apple-tv-beta">Apple TV (beta)</a> · <a href="https://bcyayay14.github.io/bluebox/">Docs</a> · <a href="https://bcyayay14.github.io/bluebox/faq.html">FAQ</a> · <a href="CHANGELOG.md">Changelog</a> · <a href="LICENSE">MIT licence</a></sub>

</div>

---

Bluebox is a free, open-source movie and TV app for iPhone, iPad and Mac, styled like Netflix. It doesn't host anything: it plays what you bring, from Stremio add-ons, torrents, debrid services, Jellyfin, Emby, Plex, WebDAV and your own files.

> **Apple TV is in beta.** The [Apple TV app](#apple-tv-beta) is out to sideload, but it hasn't been tried on a real Apple TV yet.

**New here?** The [documentation](https://bcyayay14.github.io/bluebox/) covers installing, adding sources, the player, the remote and Watch Party, and the [Help and FAQ](https://bcyayay14.github.io/bluebox/faq.html) page walks through what to do when something goes wrong.

## Take a look

[![Plays what you bring: Settings › Sources and Torrents & Debrid on the Mac](docs/images/sources.png)](https://bcyayay14.github.io/bluebox/sources.html)

[![Watch Party: a friend's invitation, with who's ready and their own copy found](docs/images/party.png)](https://bcyayay14.github.io/bluebox/watch-party.html)

[![Your iPhone drives the Mac: the remote with Skip Intro in front of a title page](docs/images/remote.png)](https://bcyayay14.github.io/bluebox/remote.html)

[![Stats for nerds: the live graph, video, buffer and torrent details over a film](docs/images/stats.png)](https://bcyayay14.github.io/bluebox/player.html)

[![Profiles and Kids: Who's Watching, and Settings › Profiles](docs/images/profiles.png)](https://bcyayay14.github.io/bluebox/profiles.html)

[![Your colour, your language: Settings › Appearance and Language](docs/images/colours.png)](https://bcyayay14.github.io/bluebox/)

[![Downloads on the Mac and iPhone](docs/images/downloads.png)](https://bcyayay14.github.io/bluebox/sources.html#downloads)

<sub>Screenshots of Bluebox with Blender Studio's open films (Creative Commons), artwork from TMDB.</sub>

## iPhone and iPad

**AltStore, SideStore or Feather:** tap **[Add to AltStore](https://bcyayay14.github.io/bluebox/add.html?to=altstore)** on your iPhone. The [add page](https://bcyayay14.github.io/bluebox/add.html) also has SideStore and Feather buttons.

**FlareStore, ESign or anything else:** add this source (use the copy button on the right of the box):

```
https://raw.githubusercontent.com/BCYAYAY14/bluebox/main/source.json
```

1. Open your sideloading app and go to **Sources**.
2. Tap **+** and paste the link.
3. Open **Bluebox** in the source and tap **Get**. New versions show up there as updates.

Prefer the file? [Download the latest IPA](https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox.ipa) and sideload it.

## Mac

1. [Download Bluebox for Mac](https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox-mac.dmg).
2. Open the DMG and drag **Bluebox** to **Applications**.
3. Open Bluebox. It isn't notarized, so the first time macOS says it can't check it. Click **Done**, then go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to Bluebox. macOS only asks once per version.

Needs macOS 15 or later on an Apple silicon Mac.

## Apple TV (beta)

> **Beta: not yet tried on a real Apple TV.** It has only run on Apple's tvOS simulator so far. If you try it, please [say how it went](https://github.com/BCYAYAY14/bluebox/issues): whether it opens, plays an MKV, fills the Top Shelf and takes your sources from the iPhone.

1. [Download the Apple TV IPA](https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox-tv.ipa).
2. On the Apple TV, open **Settings › Remotes and Devices › Remote App and Devices**, so a computer on the same network can pair with it.
3. Install the IPA with [Sideloadly](https://sideloadly.io) (Mac or Windows: choose the Apple TV, drop in the IPA, sign in with your Apple ID and click **Start**) or [atvloadly](https://github.com/bitxeno/atvloadly) (Docker on Linux, and it refreshes the app for you).

With a free Apple ID the app stops opening after 7 days until it's refreshed; that's Apple's limit. Needs tvOS 18 or later.

On the TV there are no files to open, so folders and .torrent files stay on the iPhone and Mac. Media servers and add-ons come over from the iPhone with **Settings › Sources › Send Sources from iPhone**. tvOS can clear the TV's storage when it runs short; Bluebox then gets your library back from your account or Trakt. The Top Shelf shows Continue Watching and My List. The iPhone remote can start things on the TV and drive the player, while menus stay with the Siri Remote.

## What it does

- **A Netflix-style home:** Continue Watching, My List, your own lists and smart lists, Top Picks, what's new, your add-ons' own catalogs as rows, and collection pages.
- **Plays what you bring:** Stremio add-ons, torrents (streamed while they download), debrid services (Real-Debrid, AllDebrid, Debrid-Link and more), Jellyfin, Emby and Plex with progress synced both ways, WebDAV folders, direct links and your own files.
- **A proper player:** subtitles in your style (and searched online), audio and subtitle tracks, chapters, skip intro and credits, an equaliser, picture in picture, AirPlay, speed control, and detailed stats for nerds with Copy Diagnostics for bug reports. Or open videos in VLC, IINA, mpv, Infuse and others.
- **Watch Party:** watch in step with friends, with a lobby, chat and reactions. Each person plays their own copy, and friends join with a link or a code.
- **Your iPhone as a remote** for the whole Mac app: browse with a touch pad or a pointer, open a title, play, skip and pick tracks.
- **Downloads** for watching offline, with Smart Downloads that keep the next episodes ready and clear the watched ones.
- **Profiles,** each with its own lists, progress and statistics, and Kids profiles with maturity limits and a PIN.
- **Optional sync** of lists, progress and settings between your devices, through your own free Supabase project, plus Trakt.
- **Widgets, Siri and Spotlight** for Continue Watching and Up Next.
- **Your colour and language:** ten theme colours (the app icon follows), and nine languages.
- **Privacy & Features:** every feature that could feel invasive has its own switch in Settings.
- **Coming soon:** an Apple TV app.

## Building from source

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

The code is in the [`Bluebox`](Bluebox) folder.

```bash
brew install xcodegen
cd Bluebox && xcodegen generate && open Bluebox.xcodeproj
```

Pick the **Bluebox-iOS**, **Bluebox-macOS** or **Bluebox-tvOS** scheme. Set your own team under Signing & Capabilities, or change `DEVELOPMENT_TEAM` in `project.yml`. The torrent engine ships prebuilt, with its wrapper's source in `Packages/BlueboxKit/LibTorrent/LibTorrentEngine`. To build it yourself (libtorrent 2.1, checksum-verified, for iOS, tvOS, their simulators and macOS):

```bash
brew install cmake ninja boost
cd Bluebox && scripts/build-libtorrent.sh
```

Nothing needs a key to build. A TMDB token, OMDb ratings and the rest are entered in the app's Settings (without TMDB, Bluebox uses Cinemeta). For built-in Supabase or Trakt defaults, copy `Config/Example.xcconfig` to `Config/Secrets.xcconfig` and fill it in.

Run the tests with:

```bash
cd Bluebox/Packages/BlueboxKit && swift test
```

Pull requests are welcome. To report a security problem, see [SECURITY.md](SECURITY.md).

## Good to know

Bluebox is a player. It doesn't host or index anything: what you watch comes from the add-ons and peers you choose, and you're responsible for having the right to watch it.

**Torrents share your IP address.** By default Bluebox streams torrents peer to peer, and uploads to other peers while it does. Everyone in the swarm can see your IP address. For more privacy, use a debrid service (Settings › Torrents & Debrid), which streams over HTTPS instead, or a VPN. You can also stop uploading: Settings › Torrents & Debrid › Upload Limit › Don't Upload.

This product uses the TMDB API but is not endorsed or certified by TMDB.

## Licence

Bluebox is released under the [MIT licence](LICENSE). Third-party components (libtorrent, Boost, VLC through SwiftVLC and others) are used under their own licences; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
