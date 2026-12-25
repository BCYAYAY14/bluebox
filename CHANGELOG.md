# Changelog

Find downloads for iPhone, iPad, Mac and Apple TV on the [Releases](https://github.com/aloosely/bluebox/releases) page. The AltStore source carries the iPhone and iPad app.

## 1.4.2 (26 December 2026)

### Downloads
- Share a finished movie or episode as a Bluebox file, then open it on another Mac, iPhone or iPad to add it to the current profile’s Downloads with its saved subtitles.
- Transfer a Bluebox file by AirDrop, external drive or USB cable through Finder File Sharing. In Downloads, choose Import Bluebox File from the menu and confirm the title, size and profile.
- Show in Finder selects the original video on Mac, and Save to Files on iPhone and iPad makes a separate video copy.

### Setup and backups
- Restore Backup now lists backups copied into the Bluebox folder on iPhone and iPad, so you can preview them even if tapping a file in the picker does nothing. In Files, copy the .blueboxbackup file directly into On My iPhone or On My iPad → Bluebox. In Settings → Account & Sync → Restore Backup, tap the filename below the Choose File button.
- You can also open a .blueboxbackup file directly from Files. Bluebox checks the contents and shows a preview before you choose Merge or Replace.
- The welcome screen keeps focus while setup is open, and its account and source buttons open the corresponding Settings pages.
- On smaller screens you can scroll to reach setup buttons when the keyboard is open.

### Navigation
- On iPad and Mac, Queue and Missing Subtitles use the Downloads back button so a second arrow no longer covers the Bluebox logo.
- Nested Settings pages on iPad show a labelled Back button in the detail pane.

## 1.4.1 (23 December 2026)

### Apple TV and handoff
- Send to Apple TV now shows the Apple TV's local IP address and port, so iPhones running in LiveContainer or on networks that block Bonjour can connect directly by address with the same 6-digit verification code.
- Key handoff discovery, listener and connection errors now appear in Settings → Advanced → App Log for easier troubleshooting.

### Updates and links
- Updated update checks, Watch Party invite links, AltStore source links and documentation to `aloosely/bluebox`.

## 1.4.0 (20 December 2026)

### Home and discovery
- Drag rows in Edit Home to reorder them on iPhone, iPad and Mac. On Apple TV, use the row menu to move them. Each profile can hide rows and rename add-on and list rows.
- Dismiss Finish Setup once and the reminder stays out of Home and the profile menu. Find the checklist again under Settings → Advanced.
- Pin lists from Trakt and MDBList, tune your recommendations, pick something at random and check upcoming releases on the calendar.
- Choose poster ratings, import a Letterboxd history and browse the add-on directory or import add-ons from Stremio.

### Live TV, add-ons and watch parties
- Browse channels and sports from compatible live add-ons, switch feeds and jump back to the live edge.
- Add a Nuvio repository and choose which plugins to enable on this device. Repositories start disabled. Only enable repositories you trust because their JavaScript can contact websites with title identifiers.
- Watch parties have updated invitations, reconnection and playback synchronization. The backend setup includes an update for private sync and remote access.

### Backups and troubleshooting
- Export and restore a backup or transfer it from an iPhone. You can include keys and add-on links protected by a passphrase.
- Settings → Advanced → App Log keeps recent events across restarts and can filter errors. Export Logs on iPhone, iPad or Mac includes a timeline of playback, source, connection and subtitle issues with timings and error codes.

### Apple TV (beta)
- Continue Watching shows time left, and the picture and synopsis follow the title you settle on. Missing artwork gets a landscape of its own.
- Browse a season with episode details alongside the list. The Resume badge stays on the episode you left, even while you browse another one.
- The player shows the current release, subtitle language and when you'll finish. Hold left or right to seek faster.
- Compare releases with the one playing and see why a match is recommended. If switching fails, return to the previous release at the same point.
- Larger search results, a preview of the selected Settings section and clearer focus make it easier to navigate from the sofa. Back returns to the button that opened a menu.

### Your iPhone remote
- Jump to Library, New & Hot or Settings on Apple TV and type into supported search and name fields from the phone.
- Preview online subtitles, adjust their timing, compare releases and open player controls on a paired device. Update both devices for the new controls.
- A phone and Apple TV on the same account can send commands directly over the local network. The account connection stays available for retries.
- Check a source from the TV, test it again or finish setup on your phone. Send a title to the phone to finish a request on your configured request site.

### Subtitles
- Search Online shows matches as each site answers. Preview a nearby line before changing tracks, retry one site or correct the search for this title.
- Each profile can choose which add-ons to use for subtitles. Bluebox explains which title details go to the add-on and labels its results.
- On Apple TV, pick the line you just heard to bring text subtitles back into sync. Check the offset and undo the adjustment if needed.
- Save a language and a preference for hearing-impaired captions for one show. When that variant is missing, Bluebox can use the regular track in the same language.
- Choose a softer white for HDR subtitles while keeping your usual style for SDR.
- Check downloads for missing subtitles, retry eligible searches together and review uncertain matches before saving.

### Library and Wrapped
- Put a show On Hold to clear it from Continue Watching without losing your place. Restore it from the profile's library.
- Wrapped adapts to shorter Mac windows and iPad rotation so the story controls and sharing options stay in reach.
- Undo stays available for eight seconds when routine updates arrive. Urgent errors still appear immediately.

## 1.3.2 (11 December 2026)

### Wrapped
- Your year in Bluebox as a story from 1 December: your hours, top shows and film, the actor you saw most, your genre, months, time of day and longest binge, with a slide that names your kind of watcher.
- Guess your hours and your top show before you find out, with confetti on the big moments and haptics and sounds on iPhone.
- The year is drawn as a bloom that travels between slides, and the last slide is a card to share as a picture, in Poster, Ticket or Bloom style.
- Everything is worked out on the device, and How This Is Worked Out says how; Wrapped can be switched off per profile, or hidden from its card.
- Last year's Wrapped stays in My Bluebox until the next one.

### Explore and smarter picks
- Search opens on Explore before you type, with chips for where to look, genre, minimum rating, years and sort, plus mood chips.
- One search covers the catalogue, your media servers and your add-ons, and each result says what can play it.
- Home's picks weigh your taste with some variety, rotate daily, leave out titles under a Minimum Rating for Picks, and say why each was picked; Personal Recommendations off stops all of it.

### Getting started
- First launch has a welcome: new or already a Bluebox user, a name and avatar, sources to add with a tap, a few titles you like and notifications, every step skippable.
- A Finish Setting Up checklist sits on Home and in the profile menu, and the AI notice appears when the subtitle tools first open rather than at launch.

### Profiles
- Add-ons belong to profiles: each shows who uses it, and a new one starts on only for the profile that added it.
- Downloads belong to profiles too, with Mine and Everyone's; a file two profiles download is stored once and stays until neither has it.

### Player
- A Tools list, volume and brightness along the screen edges, stream badges for resolution, HDR and audio, and an offer to try the next release that says why the last one failed.
- On iPhone, the play button stays after seeking, seeking no longer jumps back, and closing an episode animates cleanly.
- When a release fails, the player keeps trying the next ones (including when one fails as it opens), says it's trying rather than showing an error, and starts each episode with a clean list of what was tried.
- Closing the player can't be overtaken by a second close or a new title, nothing resumes while it closes, and the edge sliders keep up with brightness swipes and mute.

### Everywhere else
- Watch history, My List and lists sync down to your other devices again; they had been uploading but not coming back.
- Menus stay on screen, opening above or below whichever has room.
- Downloads is tidier, with one progress bar, storage in words, two-line queue rows and simpler Download Rules.
- My Bluebox's hourly chart reads properly on a phone, and auto-downloads skip episodes you've already watched.
- The Apple TV app (beta) gets roomier menus, chips, cards and episode rows.
- The website's guides are click-through, and their Settings paths open Bluebox at the named setting.
- Smoother everywhere: loading, filters, chips, settings rows, the setup checklist and player panels fade and move instead of cutting, all following Reduce Motion.
- Faster: Explore no longer reloads after every film, Search asks add-ons in parallel and shows media server results sooner, Wrapped is worked out once, My Bluebox's poster wall rests when out of sight, and Downloads no longer rebuilds on every progress tick.

## 1.3.1 (11 December 2026)

### Apple TV (beta)
- A first Apple TV app, to sideload with Sideloadly or atvloadly: it's a beta and hasn't been tried on a real Apple TV yet, only on Apple's tvOS simulator.
- Tabs run along the top, title pages open on a full-screen picture with Resume ready, and Settings shows a large icon for the section you're on.
- Media servers and add-ons come over from the iPhone with Send Sources from iPhone, since the TV has no files to open.
- If tvOS clears the TV's storage, Bluebox gets your library back from your account or Trakt, without emptying your Trakt watchlist.
- The Top Shelf shows Continue Watching and My List, and the iPhone remote can start things on the TV and drive its player.

### Steadier playback
- A debrid link that expires during a long pause is fetched again, and a torrent whose swarm dies moves to the next release, both from where you were.
- Torrents put their bandwidth on the spot a seek lands on, and warm up the end of the intro and the next episode ahead of time.
- Releases whose names show a codec AVPlayer can't play go straight to VLC, and add-on and debrid connections open after launch.
- A subtitle loaded during playback offers Sync to Audio.

### Everywhere else
- Title details and seasons are kept between launches, and a show's next episode looks for releases as its page opens.
- Sources gathers its add buttons into one Add Source menu, with a ⋯ menu on each source.
- New & Hot and episode rows put their details beside the picture on wide windows, and the iPhone's Home card fits the screen.
- Downloads clear watched episodes when the disk runs short, and Statistics opens on its last figures.

## 1.3.0 (10 December 2026)

### Faster everywhere
- The window opens as soon as your profile is ready, with sources joining behind it, and launch chores, sync and Spotlight wait a few seconds so they don't get in the way.
- Home shows its rows from last time at once, asks every Ready to Play source together (each with its own time limit) and loads genre rows alongside the lists.
- Play starts looking for add-on releases straight away when no folder or media server of yours could play the title, and the picture starts before codec and chapter details are read.
- Scrolling is smoother: shelves no longer redraw on hover, long lists build as you go, and the remote's highlight and downloads redraw only the cards they touch.
- Bluebox sleeps properly when idle, including the torrent engine, and Trakt's first sync is much quicker.

### Motion and polish
- Animations share one style across the app and follow Reduce Motion.
- Every slider is the same firm, theme-coloured slider, with a catch on the default value.
- A wrong profile PIN shakes its dots; downloads, Watch Party and posters gain hover effects and Undo.
- The player's choice bars become chips, with a Custom crop and plainly worded Rotate, Flip and Frame buttons.
- On iPhone, Subtitle Style sits beside the picture when sideways and under it when upright, instead of covering it.
- Widgets follow the theme colour.

### iPad
- Apple Pencil scrubs the timeline, with barrel roll and squeeze.
- Drag and drop, pointer and keyboard support, and full-screen video on an external display.

### Fixes
- Pull to refresh on the Cinemeta catalogue really asks for fresh lists.
- Home's add-on and Ready to Play rows no longer get overwritten by an older, slower load.
- A title page's season size estimate is worked out again after your sources change.
- Spotlight retries an update that failed instead of forgetting it.
- Subtitle fonts work when Inter or Atkinson Hyperlegible is already installed on the Mac.

## 1.2.9 (7 December 2026)

### Player
- AirPlay video now works on the Mac too.
- Return accepts Skip Intro, Skip Recap and Next Episode on the Mac.
- Drag up or down away from the scrub bar to scrub more slowly and land on the exact moment.
- Tap the time to switch between time left and time played.
- Switch Release in Tools picks another copy without leaving the player.
- Watch Again plays from the start instead of pausing itself, and speed goes up to 4×.
- Drop a subtitle file onto Bluebox while a video plays to load it.
- Subtitle search can be filtered by release name and language, and fits the iPhone's screen.
- Esc on an iPad keyboard closes the subtitle style editor before the player, and the sleep timer you set stays highlighted.
- Media keys and Control Centre play and pause through Bluebox properly, so a Watch Party follows them.
- A trailer that YouTube won't play here offers Open in YouTube instead of a blank box.

### Profiles and parental controls
- A 13+, 16+ or 18+ profile's limit now also applies to titles started from a row before their page was opened.
- Switching profiles closes the pages that were open, and Home, New & Hot and Search reload under the new profile's limit.
- Upcoming films follow the profile's limit too.
- Cancelling the PIN prompt no longer resets its five-try limit.
- Only the default profile's watching is sent to Trakt.

### Downloads
- Fixed deleting an episode from a season pack also deleting the season's other downloaded episodes.
- On iPhone, a torrent that gets nothing for five minutes stops keeping Bluebox awake in the background, and tries again while charging.
- Macs have a Wi‑Fi Only switch, so downloads on a Personal Hotspot or Low Data Mode aren't stuck waiting.
- Clear Failed empties failed downloads from the queue, and a download's menu has Go to Title.
- A downloaded episode always plays, even when no source has it any more, and specials are listed after the numbered seasons.
- Streaming caches are left out of iCloud Backup.

### Sources and subtitles
- Debrid keys inside add-on links are no longer saved with downloads; a saved release fetches a fresh link instead.
- Premiumize's cache check works, and a failed cache check no longer clears the Cached marks.
- Sort by Size now sorts by size.
- OpenSubtitles finds subtitles for titles from the Cinemeta catalogue.
- Plex servers behind a path (a reverse proxy) work, and a WebDAV server without a username can be added.
- An add-on answer with odd entries in it no longer freezes the search, and a damaged subtitle zip can't crash Bluebox.

### Watch Party
- The host can Leave Party and hand it on, and ending the party or removing someone asks first.
- The panel says when it's reconnecting or has lost the room, and a short drop while signing in no longer ends the party.
- Only the host can change the party's settings, start the countdown or queue the next episode.
- Muting reactions hides them.

### Remote control
- The skip buttons use your skip lengths, the speaker mutes and unmutes, and an iPad calls itself an iPad.

### Settings and sync
- Reset All Settings also resets downloads and the theme colour, and says when it's done.
- Per-show track choices and the SubDL key sync with your other settings.
- Switching to an account's library starts its settings sync fresh.
- Saved keys that can't be read during an upgrade are kept instead of deleted.
- Choosing Same as System for the app language offers to relaunch when it differs.
- Hidden Titles can be found with Settings search.
- In a narrow Mac window, ⌘1–⌘6 still switch tabs and the Browse menu has Add Source….

## 1.2.8 (22 November 2026)

### AI, out in the open
- A short sheet on first launch says where Bluebox uses AI (only for subtitles), that it all runs on your device, and lets you turn each part off. It comes back only when an update changes something that uses AI.
- Privacy & Features has a new AI section with the same switches, Whisper's download and Delete, and the sheet to read again.

### Subtitles
- Generated subtitles: a video with no subtitles in your language can have them written from its sound, on your device, and translated with Apple's Translation.
- Subtitle timing is remembered for each film, episode and track, and comes back the next time you play it.
- Sync to the Audio is stricter, so it says when it can't find a match instead of setting the wrong timing, and it no longer hangs on some files.
- ⌥{ and ⌥} move subtitles a whole second.
- Subtitles can't be dragged off the screen, and dragging one keeps the alignment you chose.
- The subtitle and audio tracks you pick are remembered for the whole show.
- Search Automatically asks every subtitle site that's on and keeps the file it found with the title.

### Remote control
- The remote reconnects as soon as your iPhone is unlocked, instead of after up to 20 seconds.
- The highlight moves the moment you swipe, scrubbing is lighter, and a Mac that stops answering is noticed within a couple of seconds.
- Typing a search on the iPhone reaches the Mac sooner.

### Screens
- Fixed the Play button staying grey after adding a TorBox key: title pages no longer wait for slow sources.
- New & Hot shows what has loaded instead of waiting for every row, and the iPad keeps your page when its layout changes.
- Next Episode can be cancelled, Search keeps its results when loading more fails, and a pinch no longer seeks.
- Small buttons are easier to hit, and film names in notices are never translated.

### Downloads and Settings
- A season that doesn't all fit offers to download the episodes that do, and downloads waiting for space carry on when there's room.
- A debrid download picks up with a fresh link instead of starting over, and a torrent with no one sharing it offers another release.
- Download First starts a paused or failed download again.
- A debrid key is checked before it's saved.
- Settings is grouped more clearly, with the profile's own features on one page, and more of it can be found with Settings search.

## 1.2.7 (17 November 2026)

### Smoother
- The player only redraws its clock and timeline as a film plays, not the whole screen four times a second.
- Going back to Home, a title page, My Library or a list no longer reloads the page when nothing has changed.
- Backdrops load at a sensible size instead of the full original, so heroes appear sooner and posters stay in memory.
- Scrolling on the Mac does less work for every poster, and long My Sources lists only build the rows on screen.
- Films played through VLC use far less power while paused or with subtitles off.
- The subtitle Lines page no longer searches every line again several times a second.
- Pausing, resuming or deleting many downloads at once saves once instead of once per download.

### Player
- Fixed subtitles inside some high-bitrate MKV files going missing for most of the film.
- Sync to the Audio listens with the system's newer on-device speech recognition where it's available, with no permission to ask for and more languages.
- Subtitle files can be picked from anywhere in Files, and a file that isn't subtitles is turned away instead of switching your subtitles off.
- A subtitle line being dragged stays put if its time runs out, and the guides no longer get left on screen.
- Fixed Picture in Picture becoming unavailable after switching between files in one sitting.

### Profiles
- A PIN-locked profile now asks for its PIN at the launch "Who's watching?" screen, in Manage Profiles from there, and when a Handoff arrives for it.
- Right-click or long press a profile for Delete Profile.

### Watch Party
- Nobody is dropped from the room, and the host stays host, while their copy of the film takes a while to open.
- Fixed a seek followed quickly by a pause starting everyone playing again.

### Sources and sync
- Add-ons are no longer all skipped after a spell of bad signal, and Play always asks them again.
- A season page asks each server or folder for its library once, not once per episode.
- Trakt only fetches what changed since the last sync, and coming back to the app no longer syncs everything twice.
- Changes to your lists on another device arrive straight away, and a dropped live connection is noticed within a minute.
- Deleting a finished torrent download no longer starts the torrent engine.
- Data Used This Month no longer counts the part of a stream you skipped over.

### Remote control
- A Mac with Allow Remote Control on rests when no iPhone is connected, and no longer reads the whole window every ten seconds during a film.

## 1.2.6 (31 October 2026)

### Remote control
- The Mac's window scrolls to follow the highlight, so moving down a list or a page keeps what's highlighted on screen.

### Player
- Fixed the Picture in Picture window on iPhone and iPad flashing grey and darkening every few seconds while a film played.

## 1.2.5 (31 October 2026)

### Remote control
- Swipes and Back keep working while a stream opens; Back on the iPhone cancels the loading screen.
- The highlight and pointer no longer stay drawn over the film or the loading screen, and come back on the same item when you return.
- Moving the highlight is quicker, and the ring stays on its item after the page scrolls or a new page opens.
- The iPhone switches to the player's controls more reliably while the Mac plays.
- Swipes keep to the row or column they started in, a flick after a long swipe no longer overshoots, and the pointer speeds up with a quick finger.

### Player
- Stats for nerds is far more detailed: a live graph of bitrate, buffer and download speed, and sections for video (with HDR, colour and bit depth), audio, subtitles, the stream, frames, the buffer, the torrent and sync.
- A timeline of what happened during playback: opening, buffering and how long, stalls, seeks, track changes and errors.
- Copy Diagnostics puts a report on the clipboard for bug reports, with links, keys, addresses and server names left out.
- Fixed the film carrying on playing after you paused it, on streams played through VLC.

### Website
- A documentation site with install steps, guides to sources, the player, the iPhone remote, Watch Party, profiles, sync and privacy, and a Help and FAQ page for when something goes wrong.

## 1.2.4 (31 October 2026)

### Watch Party
- Opening an invite shows an invitation instead of a form: who invited you, what's on, who's already there and ready, and whether the party is in the lobby or already playing. On the Mac it fills the window over the film's backdrop; on iPhone it's a full screen.
- Before you join, it checks your own sources for the same copy, so you know you'll be able to watch along.
- Joining as your profile, with Change for a name and colour just for this party.
- One Join Party button turns the invitation into the lobby, or opens the player at the party's moment if it's already playing.
- A locked or ended party, or a host who isn't answering, is shown on the invitation with Try Again.
- Join a Party… has eight code boxes, and pasting an invite link anywhere fills them.
- Share Invite… sends a web link that opens a small join page, so friends without Bluebox see who invited them and where to get it.

### Remote control
- On iPhone the remote opens full screen, so swiping down on the touch pad, with the highlight or the pointer, no longer closes it. The arrow at the top closes it.

## 1.2.3 (31 October 2026)

### Remote control
- One remote instead of two tabs. Above the touch pad, the iPhone shows what's highlighted on the Mac with the items either side of it and the row it's in, so you can drive without looking up.
- There's always a highlight: after a while it dims to an outline instead of disappearing, and a new page starts on its first item, so every swipe moves and every tap presses something.
- Everything you could click on the Mac can be reached: the sidebar, TV Shows and Movies, More Info and My List, See All, the search field, Downloads, every Settings row and switch, and the buttons in sheets.
- New gestures: a fast swipe jumps several items, holding at the edge keeps moving, holding opens an item's menu on both screens, two fingers scroll (and coast), and a swipe in from the left edge goes back.
- A pointer, with a two-finger tap or Use a Pointer, for clicking anything. It comes on by itself on a screen with nothing to highlight.
- At the end of what's showing, a swipe scrolls the page on and carries on.
- While something plays: Skip Intro and Next Episode appear on the iPhone when the Mac offers them, the timeline shows chapters, and circling round the pad's edge scrubs in fine steps.

## 1.2.2 (31 October 2026)

### Remote control
- Taps on the iPhone's touch pad no longer press the title page's Play button again once the film is playing. While the Mac plays, a tap plays or pauses and a swipe left or right skips 10 seconds.
- While a stream is loading, the touch pad waits, so a second tap can't start it twice.
- When nothing is highlighted on the Mac, the first tap or swipe shows the highlight: on whatever is under the Mac's pointer, or the first thing on screen. The next tap opens it.
- Sheets and overlays, like a trailer, Download Rules or the season list, keep the touch pad off the page underneath, and Back closes them.
- A page with another opened over it can't be reached by mistake, and the remote shows the highlighted item's current label, like Resume.
- A swipe the iPhone interrupts no longer leaves the touch pad stuck.

## 1.2.1 (31 October 2026)

### Settings
- A link to another page, like Language on Appearance, now opens that page properly: the Mac's sidebar moves to it, and on iPhone the back button comes back.
- The Appearance preview shows the app icon on the Mac.
- Every live preview uses the same sunset scene.
- On Subtitles, each site keeps its key, sign-in and switches together. OpenSubtitles, Subdl and debrid keys all save the same way, and the debrid key no longer saves on every keystroke.
- Each section says whose settings it holds, the same way on every page: only for you, or everyone on this device.
- Clearer wording throughout, merged duplicate sections, and every setting appears in one place and in search.

### Menus and sheets
- Right-click or touch and hold now opens Bluebox's own menu everywhere: downloads (with Show Episodes for a show), the debrid library, local files, recent searches, saved subtitle looks, the release list on the Mac, party chat and the player's Next Episode button.
- Jump to Time is a short sheet whose example fits the video, and it says why Go is greyed out.
- Join a Party is a standard form, with Cancel and Join at the top.
- Deleting downloads, a season or a list, and downloading a whole collection, ask in Bluebox's own dialog.
- Profile pictures are the same shape everywhere, and Search's filter chips show a choice in the theme colour.

### Remote control
- Picking your Mac in the iPhone's Play On menu opens the remote straight away, even when nothing is playing, and the menu has Open Remote.

## 1.2.0 (31 October 2026)

### Watch Party
- Start a party from Play's ▾ or any title's right-click menu, and watch in step with friends on your Bluebox server. Friends join with a link, or with a code in File › Join a Party….
- A chat beside the video on the Mac and iPad, and over or under it on iPhone, with replies, mentions and quick reactions that float up over everyone's video.
- A lobby with ready checks and a 3, 2, 1. Everyone's own copy is found before it starts, and the party pauses while someone catches up.
- Up next and a party queue, Step Away and Catch Up, and host tools to lock the party, hand it over or end it.

### Remote control
- A new remote on iPhone, with a touch pad, and it controls the whole Mac app: browse, open a title and play, not just the player.
- Seeking from the remote works, and the audio and subtitle buttons answer at once. Commands are confirmed and resent if lost, and the remote shows whether it's connected.
- Play On sends what you pick to the Mac.

### Finding things to watch
- Your add-ons' own catalogs can be rows on Home, each with a See All page and its own switch.
- Collection pages: a title's "Part of …" row opens the whole collection, with Play All, Download All and Add All to My List.
- Search understands years ("dune 2021"), Esc and ✕ clear it, Clear Filters appears when a filter is on, and Clear All has Undo. Search history can be turned off in Settings › Privacy.
- Widgets for Continue Watching and Up Next, Siri and Shortcuts, and your library in Spotlight.

### Sources
- Plex and WebDAV folders. Emby joins Jellyfin, and watched progress now syncs both ways with both.
- Importing files and folders works again: a folder that moves is kept with an error instead of vanishing, more video types are found, dropping several items imports them all, and there's File › Open… (⌘O).
- Fix Match corrects a file Bluebox matched to the wrong title.
- AllDebrid and Debrid-Link have the cloud library and cache check. Settings shows how many days your debrid plan has left, with a reminder three days before it ends.
- When a debrid service sends its error clip instead of the film, Bluebox says why and offers to open the service or pick another release.

### Playback
- Open Videos In: play in VLC, IINA, mpv or Infuse on the Mac, and Infuse, VLC, Outplayer, nPlayer, SenPlayer or VidHub on iPhone and iPad.
- AirPlay under VLC explains why it's greyed out and offers a release AirPlay can play.
- The next episode is found in the background, so it starts sooner.
- On iPhone, swipe to seek, and up and down for brightness and volume.

### Kids and accounts
- Settings, and editing your own restricted profile, ask for the PIN. Kids profiles block unrated titles unless Allow Unrated is on.
- Signing out warns you when changes haven't been uploaded yet, and a failed Undo offers Try Again.
- Trakt custom lists can sync (off by default).

### Look and language
- Choose Bluebox's colour from ten. The app icon and Dock icon follow it.
- Bluebox in Spanish, French, German, Italian, Brazilian Portuguese, Japanese, Korean and Simplified Chinese, chosen in Settings › Language.
- Settings is grouped into sections, with a line under each page's title saying what's there.
- One set of animations throughout, which respect Reduce Motion.

## 1.1.2 (30 October 2026)

### Subtitles
- Sync to the Audio no longer crashes Bluebox the first time it asks to use speech recognition.
- Sync to the Audio is quicker and surer. It listens to up to three parts of the film, getting the next ready while it works on the last, and stops after two if they agree. It also knows the names and unusual words in the subtitles before it listens.
- A sync carries on when you close the card, and the player tells you when it's done, with Undo.
- Subtitle files keep their timing at any speed. At 2× and above, lines used to come up late, and short ones could be missed.
- A line no longer flashes up early and disappears again for a moment, and lines in the video without an end time no longer sit on top of the next one.

### Playback
- With the system player, voices keep their pitch at every speed from 0.25× to 4×, instead of going silent below 0.5× and above 2×.
- The messages over the video (volume, speed, skipped intro, saved frame) have the player cards' look, with an icon, a level bar for volume, and Undo set apart. Pressing a key again updates the message instead of bringing it in again.

## 1.1.1 (30 October 2026)

### Playback
- A frozen picture fixes itself. Resuming something partway through could leave the picture stuck while the sound played on; Bluebox now notices within a few seconds and restarts the picture where you are.
- VLC playback is updated, with fixes for seeking, pausing and recovering H.264 video.

### Menus
- Right-click (or touch and hold) on an episode opens Bluebox's own menu, like every poster, instead of the system one.
- The ⋯ on a Continue Watching card no longer closes its menu the moment it opens.

## 1.1.0 (30 October 2026)

### Subtitles
- Subtitles stay where you drop them. Before, letting go while the controls showed lifted them straight back up, so a move looked like it had been undone.
- Drag subtitles into the black bar under a letterboxed picture, or the one above it, to keep them off the picture. This works for subtitle files and the lines Bluebox draws; text VLC draws into the picture stays on it.
- With a letterboxed video, subtitles move up only as far as the controls actually cover the picture, not as if the black bar were part of it.

## 1.0.16 (30 October 2026)

### Subtitles
- Subtitle Style opens as a panel beside the video, and the picture moves over to make room, so every change shows on the real video.
- New presets: Standard, Cinema, Boxed, Bold Outline and Large Print. They set the font and weight too. Save Current keeps a look of your own as a preset, synced with your profile.
- Choose the font in the player, from a list that shows each font in itself. Bluebox now includes Atkinson Hyperlegible and Inter, so subtitles look the same on every device. Regular, Semibold or Bold.
- Position: drag the subtitles on a small picture (or on the video) and they snap to Top, Middle or Bottom. Middle now stays Middle.
- While the controls show, subtitles move up just far enough to clear them, the video's own tracks included, and never jump. Paused, the controls fade after a few seconds like they do while playing, and the subtitles settle back.
- Settings › Subtitles uses the same presets, fonts and position picture as the player.

### Player
- An equaliser in Tools › Sound: ten bands you drag, presets (Voice, Bass Boost, Treble, Cinema, Music, Headphones), and Preamp. It's your profile's, plays with every video, and is also in Settings › Playback. HLS streams play without it.
- Night Mode works with VLC (MKV and most torrents). Before, it had no effect there. Turning it on or off no longer reopens the video, and Dialogue Boost with VLC is no longer quieter than it should be.
- Picture has Frame and Colour tabs. Long lists of choices (aspect, crop, sleep timer, speed) are segmented controls with More for the rarer ones, instead of rows of pills.
- On the Mac the switches in the player's cards are switches, not checkboxes. On iPhone the cards no longer cover the title, and every button is at least 44 points.

## 1.0.15 (30 October 2026)

### Subtitles
- Bluebox now draws plain subtitle tracks inside MKV and WebM files itself, instead of VLC. They follow every style change straight away, can be dragged and pinched, and can be the second line. Styled ASS (signs, karaoke) and picture subtitles from Blu-rays and DVDs stay with VLC.
- Subtitle files that come with a torrent are listed under their language, tagged Torrent. One is picked for you when the video has no track in your language.
- Subtitles show in Picture in Picture and on AirPlay, in your own style.
- A Lines page beside Style and Timing lists every line with its time. Search it, or click a line to play from there.
- Sync to the Audio, at the top of Timing, listens to the speech and lines the subtitles up for you, on your device. It asks for speech recognition the first time.
- Hide Sound Cues, on the Subtitle Style page, leaves out [siren wailing], ♪ lyrics and speaker names.
- Search Online looks on OpenSubtitles, Subdl, Podnapisi and your Jellyfin server at once, best match first. Subdl needs a free key in Settings › Subtitles, where each site can also be turned off.
- Fixed a dark copy of the first letters showing behind VLC's subtitles.

### Player
- Skip Intro and Skip Recap show on their own for 8 seconds, then only while the controls are up. Return still skips. Next Episode at the credits is unchanged.
- On the Mac, a click on the video plays or pauses. Double-click is still full screen.
- New keys: ⇧← and ⇧→ go to the previous or next subtitle line, C turns subtitles off and back on (crop moves to ⇧C), 0–9 jump to 0–90%, and < > step a frame.
- Fixed playback sticking on "Buffering" after stepping frame by frame, even with the whole file downloaded.

### Updates (Mac)
- Checking for, downloading and installing an update happens in place in Settings › About, with no popups. You see the size, What's New, progress with time left, and a clear reason if something fails. A background check shows a blue dot on the profile button instead of interrupting.
- The updater installs only a Bluebox signed with Bluebox's release certificate, checks the download against GitHub's checksum, and puts the old version back if the new one fails its check.

### Security
- Sign-in links no longer sign you in. Bluebox doesn't send sign-in emails, so a link like that can only come from someone else.
- Signing in to a different account asks what happens to this device's library before anything moves.
- API keys sync between devices only with Sync API Keys on (Settings › Account), which is off by default. Remove Keys from Server deletes them from your Supabase project.
- Links of add-ons you added by link, which often hold a debrid key, are kept in the Keychain, not in preferences or settings sync.
- Remote control uses private channels only your account can join. If you run your own Supabase project, run Set Up again (or Check Setup) to add the new policies, then turn off Realtime › Settings › Allow public access.
- A connect link opened from outside asks before pointing Bluebox at its server.
- Very large numbers from an add-on can no longer crash the app.
- SECURITY.md says how to report a vulnerability privately.

## 1.0.14 (30 October 2026)

### Mac
- Installing from the DMG: a new window, Bluebox's black and blue with an arrow from the app to Applications, the version, and what to do if macOS won't open Bluebox the first time. The disk shows Bluebox's icon.

### Episodes
- A watched episode shows a full blue bar under its picture, the same as one you've started, instead of a WATCHED tag.

### Fixed
- Updating from inside the Mac app failed with "hdiutil: attach failed - Operation not permitted". macOS keeps other programs out of Bluebox's own folder, so the updater now gets the download as an open file. Bluebox 1.0.13 and earlier still have the old updater: download 1.0.14 from the Releases page once, and updates work from then on.
- After an update installed, the old Bluebox never quit, so the new one never opened. Erase All Data had the same hang.

## 1.0.13 (30 October 2026)

### Player
- Picking a subtitle track or changing how subtitles look never reopens the video, so there's no rebuffer. Colour, background, outline, size and position show from the next line; font, weight and shadow take effect from the next video.
- Picking a subtitle no longer switches the audio to the file's default track.
- Opening the subtitle card no longer stutters: the track list isn't rebuilt several times a second, and ASS subtitles no longer load about 140 MB of Chinese, Japanese and Korean fonts each time they start.
- A simpler Subtitle Style card: presets, then Size, Colour, Background, Outline and Position.
- Every subtitle language is in one list that scrolls inside the card.
- Tools is three columns on a phone.
- Subtitles from files and subtitles in the video use the same font.
- Infuse as an external player: Open in Infuse on each release and finished download, and Settings › Player › Always Open in Infuse (this device only).

### Downloads
- A show's page has one ↓ button beside the season, with a menu: Download Season, Unwatched Only, As One Season Pack, and Download Rules…. While the season downloads, one thin progress line sits under the picker, with Pause and Cancel.
- Download Rules has no Use Defaults / Custom switch. Changing anything gives the show its own rules, and Reset to Settings goes back. Keep Next, Quality and Audio open a list instead of a pop-up.

### Fixed
- Torrents that reached "ready" but wouldn't play after the app had been in the background. iOS could close the stream server's socket while the app was suspended; the server now checks itself before each stream and listens again on the same port.
- Titles saved while using one catalog (TMDB or Cinemeta) still open, with their progress, downloads and My List, after switching to the other.
- A changelog, on the front page of the public repository.

## 1.0.12 (29 October 2026)

### Player
- Subtitles are listed by language. A language with several tracks opens its own list (SDH, Forced, SRT or ASS, and files).
- A new subtitle Style page, with a live sample, Look and Position tabs, a nine-spot anchor, Apply Now, and one note on what applies to the current track.
- Subtitle timing, audio delay and speed share one dial: the value in words, steps you can hold down, and a slider.
- Denser cards on a phone turned on its side.

### Fixed
- ASS subtitle tracks show again when the video carries no fonts of its own.
- Closing the player never leaves sound playing: not while a video is still opening, not after the red button, not after a second Play, and not after Cancel.
- The credits countdown waits while the video is paused or a card is open.
- Holding for 2× speed no longer sticks.
- Speed carries over between episodes.
- Esc closes an open card before it leaves full screen.
- The episode list retries when it fails to load.
- Subtitle timing starts fresh for each file.
- The second line of a two-line subtitle stays on screen.
- Downloaded subtitles no longer overwrite each other.
- Five subtitle files that failed to parse now load.
- The buffering spinner waits a moment before it shows, and never covers a card.

## 1.0.11 (29 October 2026)

- Every secret is kept in one Keychain item, so a Mac asks for Keychain access once instead of once per secret. Items saved by earlier versions are moved in, then deleted.
- Mac builds are signed with a stable certificate, so Always Allow lasts across updates.
- Mac updates: the app downloads the update itself, with progress over the window and in Settings › About, and gives up after 30 seconds without data. The helper only mounts, checks and swaps, with a time limit on each step, and says when macOS App Management blocks it.
- A subtitle change that reopens the stream keeps the audio track that was playing.

## 1.0.10 (29 October 2026)

- Mac player: changing subtitle size no longer reopens the stream, and never crashes. Font, colour and outline changes apply once the subtitle panel closes (one reopen, not one per tweak).
- Mac player: fixed a crash when switching videos (seen with AV1).

## 1.0.9 (29 October 2026)

The first release from the open-source repository, under the MIT licence. Builds 1.0.1 to 1.0.8 came out before the public history started over.

### Highlights
- **Home:** Top Picks, Because You Watched, Continue Watching that goes on to the next episode, and Not Interested.
- **Profiles:** Kids profiles and maturity limits, PIN lock, per-profile settings, and a Profiles menu on the Mac.
- **Lists:** a Library grid, list pages, Add to List, smart lists and Play All, synced between devices.
- **Search:** stable sections, filter chips, recent searches with pictures, and instant results from the cache and your library.
- **Release picker:** quality groups, chips and tags, with duplicates folded together.
- **Downloads:** whole seasons and season packs, a queue screen, show pages, and Download Rules.
- **Smart Downloads:** per-show rules, caps, a download window, upgrades, subtitles, and deleting watched episodes while keeping the next ones ready on Wi-Fi.
- **Player:** Audio & Subtitles picker with clean track names, an episodes panel, styled subtitles, torrent availability on the timeline, and anchored cards for tracks, speed and tools.
- **Sync:** API keys, add-ons, settings and lists sync through your own Supabase project, live. Sign in with a username and password, set up from one access token, and add another device.
- **Live Activity** for downloads on iPhone, a downloads item in the Mac menu bar, and iPhone as a remote for the Mac player.
- **My Bluebox:** watch statistics, a spoiler guard, always-skip per show, and release alerts.
- **Updates:** checks GitHub's latest release once a day and from Settings › About. The Mac installs it and opens again; iPhone and iPad point to AltStore.
- **Settings › Storage:** Clear Search History and Erase All Data.
- A custom About window on the Mac.

### Fixed
- Torrent downloads keep running in the background on iPhone and iPad.
- Home retries dropped requests and keeps the lists that did load.
- Searches no longer get stuck.
- The Mac app always opens with its main window, and Window › Bluebox (⌘0) brings it back.
- The Mac app no longer hangs at launch (the menu-bar downloads item rebuilt the window in a loop), and a Keychain prompt can no longer freeze it before the window appears.
- The player no longer hangs when stretching video.
- The Dynamic Island stays hidden while the player is up.
