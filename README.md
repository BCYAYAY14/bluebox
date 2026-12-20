<div align="center">

<img src="docs/banner.png" alt="Bluebox: movies and TV from your own sources, on iPhone, iPad and Mac">

<br><br>

<a href="https://bcyayay14.github.io/bluebox/add.html?to=altstore"><img src="https://img.shields.io/badge/Add_to_AltStore-3D7AFF?style=for-the-badge&logo=appstore&logoColor=white" alt="Add to AltStore"></a>
&nbsp;
<a href="#iphone-and-ipad"><img src="https://img.shields.io/badge/Add_to_FlareStore-1C1C1E?style=for-the-badge&logo=appstore&logoColor=white" alt="Add to FlareStore"></a>
&nbsp;
<a href="https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox-mac.dmg"><img src="https://img.shields.io/badge/Download_for_Mac-1C1C1E?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac"></a>
&nbsp;
<a href="#apple-tv-beta"><img src="https://img.shields.io/badge/Apple_TV-beta-1C1C1E?style=for-the-badge&logo=appletv&logoColor=white" alt="Apple TV (beta)"></a>

<sub><a href="https://github.com/BCYAYAY14/bluebox/releases/latest">Latest release</a> · iOS 18 and later · Apple silicon Macs · tvOS 18 and later (beta) · <a href="https://bcyayay14.github.io/bluebox/">Docs</a> · <a href="https://bcyayay14.github.io/bluebox/faq.html">FAQ</a> · <a href="CHANGELOG.md">Changelog</a> · <a href="LICENSE">MIT licence</a></sub>

</div>

---

Bluebox is a free, open-source movie and TV app for iPhone, iPad, Mac and Apple TV, styled like Netflix. It doesn't host anything: it plays what you bring, from Stremio add-ons, torrents, debrid services, Jellyfin, Emby, Plex, WebDAV and your own files.

**New here?** The [documentation](https://bcyayay14.github.io/bluebox/) covers installing, adding sources, the player, the remote and Watch Party, and the [Help and FAQ](https://bcyayay14.github.io/bluebox/faq.html) page walks through what to do when something goes wrong.

**On this page:** [Install](#install) · [At a glance](#at-a-glance) · [Everything it does](#everything-it-does) · [Building from source](#building-from-source) · [Good to know](#good-to-know)

## Install

### iPhone and iPad

**AltStore, SideStore or Feather:** tap **[Add to AltStore](https://bcyayay14.github.io/bluebox/add.html?to=altstore)** on your iPhone. The [add page](https://bcyayay14.github.io/bluebox/add.html) also has SideStore and Feather buttons.

**FlareStore, ESign or anything else:** add this source (use the copy button on the right of the box), then open **Bluebox** in it and tap **Get**. New versions show up there as updates.

```
https://raw.githubusercontent.com/BCYAYAY14/bluebox/main/source.json
```

Prefer the file? [Download the latest IPA](https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox.ipa) and sideload it.

### Mac

[Download Bluebox for Mac](https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox-mac.dmg), open the DMG and drag **Bluebox** to **Applications**. It isn't notarized, so the first time you open it macOS says it can't check it: click **Done**, then go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to Bluebox. macOS only asks once per version. Needs macOS 15 or later on an Apple silicon Mac.

### Apple TV (beta)

> **Beta: not yet tried on a real Apple TV.** It has only run on Apple's tvOS simulator so far. If you try it, please [say how it went](https://github.com/BCYAYAY14/bluebox/issues): whether it opens, plays an MKV, fills the Top Shelf and takes your sources from the iPhone.

1. [Download the Apple TV IPA](https://github.com/BCYAYAY14/bluebox/releases/latest/download/Bluebox-tv.ipa).
2. On the Apple TV, open **Settings › Remotes and Devices › Remote App and Devices**, so a computer on the same network can pair with it.
3. Install the IPA with [Sideloadly](https://sideloadly.io) (Mac or Windows: choose the Apple TV, drop in the IPA, sign in with your Apple ID and click **Start**) or [atvloadly](https://github.com/bitxeno/atvloadly) (Docker on Linux, and it refreshes the app for you).

With a free Apple ID the app stops opening after 7 days until it's refreshed; that's Apple's limit. Needs tvOS 18 or later.

On the TV there are no files to open, so folders and .torrent files stay on the iPhone and Mac. Media servers and add-ons come over from the iPhone with **Settings › Sources › Send Sources from iPhone**. tvOS can clear the TV's storage when it runs short; Bluebox then gets your library back from your account or Trakt. The Top Shelf shows Continue Watching and My List. The iPhone remote can start things on the TV and drive the player, while menus stay with the Siri Remote.

## At a glance

<table>
<tr>
<td width="50%" valign="top"><a href="https://bcyayay14.github.io/bluebox/sources.html"><img src="docs/images/sources.png" alt="Settings › Sources and Torrents & Debrid on the Mac"></a><br><b>Plays what you bring.</b> Add-ons, torrents, debrid, Jellyfin, Emby, Plex, WebDAV and your own files.</td>
<td width="50%" valign="top"><a href="https://bcyayay14.github.io/bluebox/watch-party.html"><img src="docs/images/party.png" alt="Watch Party: a friend's invitation, with who's ready and their own copy found"></a><br><b>Watch Party.</b> Watch in step with friends, with a lobby, chat and reactions.</td>
</tr>
<tr>
<td valign="top"><a href="https://bcyayay14.github.io/bluebox/remote.html"><img src="docs/images/remote.png" alt="The iPhone remote with Skip Intro in front of a title page"></a><br><b>Your iPhone drives the Mac.</b> Browse, play, skip and pick tracks from a touch pad.</td>
<td valign="top"><a href="https://bcyayay14.github.io/bluebox/player.html"><img src="docs/images/stats.png" alt="Stats for nerds: the live graph, video, buffer and torrent details over a film"></a><br><b>A proper player.</b> Subtitles in your style, tracks, chapters, skip intro and stats for nerds.</td>
</tr>
<tr>
<td valign="top"><a href="https://bcyayay14.github.io/bluebox/profiles.html"><img src="docs/images/profiles.png" alt="Who's Watching, and Settings › Profiles"></a><br><b>Profiles and Kids.</b> Each with its own lists and progress; maturity limits and PINs.</td>
<td valign="top"><a href="https://bcyayay14.github.io/bluebox/sources.html#downloads"><img src="docs/images/downloads.png" alt="Downloads on the Mac and iPhone"></a><br><b>Downloads.</b> Whole seasons offline; Smart Downloads keep the next episodes ready.</td>
</tr>
<tr>
<td valign="top"><a href="https://bcyayay14.github.io/bluebox/"><img src="docs/images/colours.png" alt="Settings › Appearance with the ten theme colours, and Settings › Language"></a><br><b>Your colour, your language.</b> Ten theme colours, with the icon to match, and nine languages.</td>
<td valign="top"><a href="#apple-tv-beta"><img src="docs/images/appletv.png" alt="Bluebox on Apple TV: a title page with its full-screen picture"></a><br><b>Apple TV (beta).</b> Tabs along the top, full-screen title pages and the Top Shelf.</td>
</tr>
</table>

<sub>Screenshots of Bluebox with Blender Studio's open films (Creative Commons), artwork from TMDB.</sub>

## Everything it does

<details>
<summary>The full list</summary>

- **A Netflix-style home:** Continue Watching, My List, your own lists and smart lists, Top Picks, what's new, your add-ons' own catalogs as rows, and collection pages.
- **Plays what you bring:** Stremio add-ons, torrents (streamed while they download), debrid services (Real-Debrid, AllDebrid, Debrid-Link and more), Jellyfin, Emby and Plex with progress synced both ways, WebDAV folders, direct links and your own files.
- **A proper player:** subtitles in your style (and searched online), audio and subtitle tracks, chapters, skip intro and credits, an equaliser, picture in picture, AirPlay, speed control, and detailed stats for nerds with Copy Diagnostics for bug reports. Or open videos in VLC, IINA, mpv, Infuse and others.
- **Watch Party:** watch in step with friends, with a lobby, chat and reactions. Each person plays their own copy, and friends join with a link or a code.
- **Your iPhone as a remote** lets you browse on Mac or Apple TV, open titles, skip and pick tracks. On Apple TV you can also type into supported fields, preview subtitles and compare releases. Update both devices for the new controls.
- **Live TV and sports** from compatible add-ons, with feed switching and a shortcut back to live playback.
- **Optional Nuvio plugins** stay disabled until you enable them on each device. Only use repositories you trust. Plugins run third-party JavaScript that can contact websites with title identifiers.
- **Troubleshooting** is under Settings → Advanced → App Log. On iPhone, iPad or Mac, choose Export Logs to share recent events, timings and error codes with a bug report.
- **Downloads** for watching offline, with Smart Downloads that keep the next episodes ready and clear the watched ones.
- **Profiles,** each with its own lists, progress and statistics, and Kids profiles with maturity limits and a PIN.
- **Optional sync** of lists, progress and settings between your devices, through your own free Supabase project, plus Trakt.
- **Widgets, Siri, Spotlight and the Top Shelf** for Continue Watching and Up Next.
- **Your colour and language:** ten theme colours (the app icon follows), and nine languages.
- **Privacy & Features:** every feature that could feel invasive has its own switch in Settings.
- **Apple TV (beta):** the same library on the TV, with sources sent over from the iPhone.

</details>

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
