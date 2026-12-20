import Foundation

/// Every setting by name, so Settings search can find it. Add a line here
/// when you add a setting.
enum SettingsSearchIndex {
    struct Entry: Identifiable, Hashable, Sendable {
        let title: String
        let page: SettingsPage
        let section: String
        var keywords: [String] = []
        /// iPhone and iPad only (hidden from the Mac's search).
        var phoneOnly = false
        /// Mac only (hidden from iPhone and iPad's search).
        var macOnly = false
        /// Apple TV only; and hidden on the Apple TV (Send to Apple TV is the iPhone's).
        var tvOnly = false
        var notTV = false
        /// A page one level down from `page` that holds the row ("Torrent Engine").
        var subpage: String?
        var id: String { "\(page.rawValue)/\(subpage.map { $0 + "/" } ?? "")\(section)/\(title)" }
        var location: String {
            if let subpage { return "\(page.title) › \(subpage)" }
            return section.isEmpty ? page.title : "\(page.title) › \(section)"
        }
    }

    private static let engine = TorrentEngineSettingsPage.title
    private static let addons = AddonsSettingsPage.title

    static let entries: [Entry] = [
        // Account & Sync
        .init(title: "Supabase Project", page: .account, section: "Account", keywords: ["server", "sync", "url", "anon key", "backend"]),
        .init(title: "Sign In", page: .account, section: "Account", keywords: ["email", "code", "apple", "sign out", "login"]),
        .init(title: "Sync Now", page: .account, section: "Account", keywords: ["cloud", "icloud"]),
        .init(title: "Sync API Keys", page: .account, section: "Account", keywords: ["keychain", "keys", "tokens", "debrid", "add-on links"]),
        .init(title: "Backup & Restore", page: .account, section: "Account",
              keywords: ["backup", "restore", "snapshot", "export", "import", "blueboxbackup", "passphrase", "encrypt", "transfer"]),
        .init(title: "Send to Apple TV", page: .account, section: "Account", keywords: ["tv", "keys", "debrid", "pair", "remote"],
              phoneOnly: true, notTV: true),
        .init(title: "Get Your Keys from iPhone", page: .account, section: "Account", keywords: ["phone", "keys", "debrid", "pair"],
              tvOnly: true),
        .init(title: "Change Server", page: .account, section: "Server", keywords: ["disconnect", "project"]),
        .init(title: "Trakt", page: .account, section: "Trakt", keywords: ["watchlist", "history", "scrobble"]),
        .init(title: "Sync Lists with Trakt", page: .account, section: "Trakt", keywords: ["custom lists", "lists", "trakt"]),
        .init(title: "Letterboxd", page: .account, section: "Letterboxd",
              keywords: ["letterboxd", "csv", "zip", "import", "diary", "rss", "watched", "watchlist", "ratings"]),
        // Profiles
        .init(title: "Add Profile", page: .profiles, section: "Profiles", keywords: ["kids", "user", "who's watching"]),
        .init(title: "Switch Profile", page: .profiles, section: "Profiles"),
        .init(title: "Edit Profile", page: .profiles, section: "Profiles", keywords: ["name", "avatar", "colour", "color", "delete", "pin", "lock", "kids", "maturity", "rating"]),
        .init(title: "Allow Unrated Titles", page: .profiles, section: "Profiles", keywords: ["kids", "unrated", "no rating", "maturity", "parental"]),
        .init(title: "Kids Profile", page: .profiles, section: "Profiles", keywords: ["children", "child", "family", "maturity", "parental"]),
        .init(title: "Profile Lock", page: .profiles, section: "Profiles", keywords: ["pin", "passcode", "lock", "parental", "password"]),
        // Appearance
        .init(title: "Theme Colour", page: .appearance, section: "Theme Colour",
              keywords: ["theme", "color", "colour", "accent", "tint", "app icon", "logo", "dock", "purple", "pink", "red", "orange", "green", "appearance"]),
        .init(title: "Poster Rating Badges", page: .appearance, section: "Poster Rating Badges",
              keywords: ["ratings", "badges", "rpdb", "rating poster database", "imdb", "tmdb", "scores", "posters"]),
        .init(title: "RPDB API Key", page: .appearance, section: "Poster Rating Badges",
              keywords: ["rpdb", "rating poster database", "api key", "posters", "ratings"]),
        // Appearance › App Language (the device's); Languages (the profile's audio and subtitles)
        .init(title: "App Language", page: .appearance, section: "Bluebox",
              keywords: ["language", "translate", "english", "español", "français", "deutsch", "日本語", "locale", "region"]),
        .init(title: "Audio Language", page: .languages, section: "Audio", keywords: ["dub", "track", "language"]),
        .init(title: "Preferred Language", page: .languages, section: "Subtitles", keywords: ["captions", "subtitle language"]),
        .init(title: "Second Language", page: .languages, section: "Subtitles", keywords: ["dual subtitles", "learn"]),
        .init(title: "Turn On Subtitles", page: .languages, section: "Subtitles", keywords: ["forced", "foreign audio", "automatic", "when"]),
        // Playback
        .init(title: "Autoplay Next Episode", page: .playback, section: "Only for You", keywords: ["up next", "binge", "auto play"]),
        .init(title: "Player", page: .playback, section: "Player", keywords: ["engine", "vlc", "avplayer", "mkv", "picture in picture", "airplay"]),
        .init(title: "Start Playing", page: .playback, section: "Starting Playback", keywords: ["resume", "continue", "beginning", "start over"]),
        .init(title: "Default Speed", page: .playback, section: "Starting Playback", keywords: ["rate", "faster", "slower"]),
        .init(title: "Skip Back", page: .playback, section: "Controls", keywords: ["rewind", "interval", "seconds", "arrow"]),
        .init(title: "Skip Forward", page: .playback, section: "Controls", keywords: ["fast forward", "interval", "seconds", "arrow"]),
        .init(title: "Swipe Gestures", page: .playback, section: "Controls", keywords: ["swipe", "seek", "brightness", "volume", "gesture", "drag"], phoneOnly: true),
        .init(title: "Countdown", page: .playback, section: "Episodes", keywords: ["up next", "timer", "autoplay"]),
        .init(title: "Skip Intro", page: .playback, section: "Skipping", keywords: ["recap", "opening", "automatic", "button"]),
        .init(title: "Skip Credits", page: .playback, section: "Skipping", keywords: ["end credits", "next episode", "outro"]),
        .init(title: "Skip Recap", page: .playback, section: "Skipping", keywords: ["previously on", "recap", "automatic"]),
        .init(title: "Always Skipping", page: .playback, section: "Always Skipping", keywords: ["always for this show", "skip intro", "skip credits", "per show", "profile"]),
        .init(title: "Shows with Skipping Off", page: .playback, section: "Skipping", keywords: ["skip intro", "don't skip", "list"]),
        .init(title: "Shows Ignoring Community Times", page: .playback, section: "Skipping", keywords: ["theintrodb", "introdb", "crowd", "wrong time", "community intro timestamps"]),
        .init(title: "Dialogue Boost", page: .playback, section: "Audio", keywords: ["speech", "voices", "centre", "center", "clarity"]),
        .init(title: "Equaliser", page: .playback, section: "Equaliser", keywords: ["equalizer", "eq", "bass", "treble", "sound", "audio", "preset"]),
        .init(title: "Night Mode", page: .playback, section: "Audio", keywords: ["loud", "quiet", "compressor", "volume", "late"]),
        .init(title: "Open Videos In", page: .playback, section: "External Player", keywords: ["infuse", "vlc", "iina", "mpv", "nplayer", "vidhub", "external", "player", "open in", "dolby vision", "atmos"]),
        .init(title: "Preview Thumbnails While Scrubbing", page: .playback, section: "Player", keywords: ["scrub", "seek", "timeline", "frames"]),
        .init(title: "Handoff", page: .playback, section: "Player", keywords: ["continuity", "other devices", "iphone", "ipad", "mac"]),
        .init(title: "Show Party Messages Over the Video", page: .playback, section: "Player",
              keywords: ["watch party", "chat", "messages", "bubbles", "together"]),
        .init(title: "Autoplay Previews", page: .playback, section: "Previews", keywords: ["trailer", "hero", "video", "muted"]),
        .init(title: "Scrobble What You Watch", page: .playback, section: "Trakt", keywords: ["trakt", "history", "now watching"]),
        // Subtitles
        .init(title: "Default Delay", page: .subtitles, section: "Timing", keywords: ["offset", "sync", "timing"]),
        .init(title: "Subtitle Style", page: .subtitles, section: "Presets", keywords: ["font", "size", "colour", "color", "outline", "shadow", "background", "position", "preset", "weight", "alignment", "atkinson", "inter", "large print", "save look"]),
        .init(title: "Font", page: .subtitles, section: "Font", keywords: ["typeface", "atkinson", "inter", "subtitle font"]),
        .init(title: "Weight", page: .subtitles, section: "Font", keywords: ["bold", "thin", "heavy", "subtitle font"]),
        .init(title: "Hide Sound Cues", page: .subtitles, section: "Look", keywords: ["sdh", "hearing impaired", "sounds", "lyrics", "music", "speaker names"]),
        .init(title: "Softer White for HDR", page: .subtitles, section: "HDR", keywords: ["hdr10", "dolby vision", "hlg", "brightness", "subtitle colour", "white"]),
        .init(title: "Move Up for Player Controls", page: .subtitles, section: "Position", keywords: ["controls", "overlap", "position", "avoid"]),
        .init(title: "Second Language Size", page: .subtitles, section: "Second Language", keywords: ["dual subtitles", "colour", "color", "learn"]),
        .init(title: "OpenSubtitles API Key", page: .subtitles, section: "OpenSubtitles", keywords: ["search", "download", "sign in"]),
        .init(title: "Search Automatically", page: .subtitles, section: "OpenSubtitles", keywords: ["opensubtitles", "auto"]),
        .init(title: "Include OpenSubtitles in Search Online", page: .subtitles, section: "OpenSubtitles", keywords: ["include in search online", "subtitle sites"]),
        .init(title: "Include Subdl in Search Online", page: .subtitles, section: "Subdl", keywords: ["include in search online", "subtitle sites"]),
        .init(title: "AI and Whisper", page: .subtitles, section: "Generated Subtitles", keywords: ["ai", "whisper", "generate", "privacy"]),
        .init(title: "Saved Subtitles", page: .subtitles, section: "Generated Subtitles", keywords: ["generated", "storage", "delete", "space"]),
        .init(title: "Subdl API Key", page: .subtitles, section: "Subdl", keywords: ["subdl", "subtitle sites", "search"]),
        .init(title: "Subtitle Add-ons", page: .subtitles, section: "Subtitle Add-ons", keywords: ["stremio", "search online", "subtitle providers"]),
        .init(title: "Search Online Sites", page: .subtitles, section: "Search Online",
              keywords: ["opensubtitles", "subdl", "podnapisi", "jellyfin", "subtitle sites"]),
        // Picture
        .init(title: "Brightness", page: .picture, section: "Every Video Starts With", keywords: ["picture", "video", "dark", "light"]),
        .init(title: "Contrast", page: .picture, section: "Every Video Starts With", keywords: ["picture", "video"]),
        .init(title: "Saturation", page: .picture, section: "Every Video Starts With", keywords: ["picture", "video", "colour", "color", "vivid"]),
        // Mobile Data (iPhone and iPad)
        .init(title: "Streaming on Mobile Data", page: .mobileData, section: "Streaming",
              keywords: ["cellular", "ask first", "wifi", "wi-fi", "4g", "5g", "stream over cellular", "network"], phoneOnly: true),
        .init(title: "Video Quality on Mobile Data", page: .mobileData, section: "Streaming", keywords: ["data saver", "cellular", "720p", "1080p", "resolution"], phoneOnly: true),
        .init(title: "Torrents on Mobile Data", page: .mobileData, section: "Torrents", keywords: ["cellular", "debrid only", "peer to peer", "p2p"], phoneOnly: true),
        .init(title: "Downloads on Wi‑Fi Only", page: .mobileData, section: "Downloads", keywords: ["cellular", "wifi", "wi-fi", "mobile data", "downloads"], phoneOnly: true),
        .init(title: "Data Used This Month", page: .mobileData, section: "Data Used", keywords: ["cellular", "usage", "counter", "reset", "low data mode"], phoneOnly: true),
        // Torrents & Debrid
        .init(title: "Find Releases with Add-ons", page: .torrents, section: "", keywords: ["stremio", "torrentio", "stremthru", "comet"]),
        .init(title: "Add-ons", page: .torrents, section: "Add-ons", keywords: ["stremio", "manifest", "add by link", "install", "order", "priority", "health", "torrentio", "stremthru", "comet"]),
        .init(title: "Test Add-ons", page: .torrents, section: "Add-ons"),
        .init(title: "Add-on Catalogs on Home", page: .torrents, section: "Rows on Home", keywords: ["catalog", "lists", "rows", "home", "board", "trakt", "stremio"],
              subpage: addons),
        .init(title: "Add-on Directory", page: .torrents, section: "Discover & Import", keywords: ["stremio", "community", "browse", "discover", "catalog", "streams", "subtitles", "install"], subpage: addons),
        .init(title: "Import from Stremio", page: .torrents, section: "Discover & Import", keywords: ["stremio", "account", "login", "authkey", "migrate", "library", "watchlist", "addons"], subpage: addons),
        .init(title: "Add Add-on by Link", page: .torrents, section: "Add by Link", keywords: ["stremio", "manifest", "url", "install", "custom"], subpage: addons),
        .init(title: "Add-on Order", page: .torrents, section: "Your Add-ons", keywords: ["order", "priority", "remove", "reorder"], subpage: addons),
        .init(title: "Torrentio", page: .torrents, section: "Your Add-ons", keywords: ["add-on", "turn on", "turn off"], subpage: addons),
        .init(title: "StremThru Torz", page: .torrents, section: "Your Add-ons", keywords: ["stremthru", "add-on", "turn on", "turn off"], subpage: addons),
        .init(title: "Comet", page: .torrents, section: "Your Add-ons", keywords: ["add-on", "turn on", "turn off", "debrid"], subpage: addons),
        .init(title: "Debrid Service", page: .torrents, section: "Debrid", keywords: ["real-debrid", "realdebrid", "premiumize", "alldebrid", "torbox", "debridlink", "api key"]),
        .init(title: "Debrid API Key", page: .torrents, section: "Debrid", keywords: ["key", "token", "real-debrid", "premiumize", "alldebrid", "torbox", "debridlink", "remove"]),
        .init(title: "Share Key with Community Add-ons", page: .torrents, section: "Debrid", keywords: ["stremthru", "comet", "api key"]),
        .init(title: "Check What's Cached", page: .torrents, section: "Debrid", keywords: ["cache", "instant", "torbox", "premiumize", "debridlink"]),
        .init(title: "Debrid Plan", page: .torrents, section: "Debrid", keywords: ["expiry", "expires", "days left", "subscription", "premium", "renew"]),
        .init(title: "Remind Before the Plan Ends", page: .torrents, section: "Debrid", keywords: ["notification", "expiry", "expires", "subscription", "renew"]),
        .init(title: "Same Group Next Episode", page: .torrents, section: "Releases", keywords: ["release group", "binge", "remember", "episode"]),
        .init(title: "Upload Limit", page: .torrents, section: "Uploads and Cache", keywords: ["seeding", "upload", "share"], subpage: engine),
        .init(title: "Add-on Timeout", page: .torrents, section: "Advanced", keywords: ["slow", "wait", "seconds"], subpage: engine),
        .init(title: "Sort By", page: .torrents, section: "Releases", keywords: ["seeders", "size", "quality"]),
        .init(title: "Preferred Resolution", page: .torrents, section: "Releases", keywords: ["4k", "1080p", "720p", "quality"]),
        .init(title: "Hidden Qualities", page: .torrents, section: "Releases", keywords: ["cam", "screener", "filter"]),
        .init(title: "Maximum Peers", page: .torrents, section: "Streaming", keywords: ["connections", "speed"], subpage: engine),
        .init(title: "Torrents Tried at Once", page: .torrents, section: "Streaming", keywords: ["race", "speed", "start"], subpage: engine),
        .init(title: "Start Playing After", page: .torrents, section: "Streaming", keywords: ["buffer", "prebuffer", "speed"], subpage: engine),
        .init(title: "Buffer at Most", page: .torrents, section: "Streaming", keywords: ["buffer", "prebuffer"], subpage: engine),
        .init(title: "Find Releases Early", page: .torrents, section: "Releases", keywords: ["prefetch", "speed", "start"]),
        .init(title: "Try the Next Release", page: .torrents, section: "Releases", keywords: ["fallback", "retry", "failed", "automatic", "another source"]),
        .init(title: "Keep Streams", page: .torrents, section: "Uploads and Cache", keywords: ["cache size", "stream cache"], subpage: engine),
        .init(title: "Clear Stream Cache", page: .torrents, section: "Uploads and Cache", keywords: ["delete", "space"], subpage: engine),
        .init(title: "Extra Trackers", page: .torrents, section: "Advanced", keywords: ["announce", "udp"], subpage: engine),
        .init(title: "Stream Server Port", page: .torrents, section: "Advanced", keywords: ["localhost", "port"], subpage: engine),
        .init(title: "StremThru Server", page: .torrents, section: "Advanced", keywords: ["host", "self-hosted"], subpage: engine),
        .init(title: "Torrent Engine", page: .torrents, section: "Advanced", keywords: ["libtorrent", "peers", "buffer", "upload", "cache", "port"]),
        // Downloads
        .init(title: "Downloads Space Used", page: .downloads, section: "On This Device", keywords: ["storage", "offline"]),
        .init(title: "Manage Downloads", page: .downloads, section: "On This Device", keywords: ["delete", "pause", "resume", "offline"]),
        .init(title: "Simultaneous Downloads", page: .downloads, section: "Downloading", keywords: ["queue", "concurrent", "at once"]),
        .init(title: "Wi‑Fi Only", page: .downloads, section: "Downloading", keywords: ["wifi", "wi-fi", "hotspot", "mobile data", "low data mode"], macOnly: true),
        .init(title: "Smart Downloads", page: .downloads, section: "Smart Downloads",
              keywords: ["next episode", "delete after watching", "auto", "series"]),
        .init(title: "Keep Next Episodes", page: .downloads, section: "Smart Downloads", keywords: ["series", "auto"]),
        .init(title: "Delete Watched Films", page: .downloads, section: "Smart Downloads", keywords: ["remove", "space", "movies"]),
        .init(title: "Storage Limit", page: .downloads, section: "Smart Downloads", keywords: ["space", "gb", "full", "make room"]),
        .init(title: "Delete After Watching", page: .downloads, section: "Smart Downloads", keywords: ["episodes", "remove", "watched"]),
        .init(title: "Smart Downloads Can Delete Watched Downloads", page: .downloads, section: "What Bluebox Does on Its Own",
              keywords: ["delete", "remove", "automatic", "make room", "storage", "privacy"]),
        .init(title: "Follow Watching on Other Devices", page: .downloads, section: "What Bluebox Does on Its Own",
              keywords: ["sync", "trakt", "other devices", "progress", "privacy"]),
        .init(title: "Download Window", page: .downloads, section: "What Bluebox Does on Its Own",
              keywords: ["overnight", "night", "charging", "battery", "schedule"]),
        .init(title: "Subtitles With Downloads", page: .downloads, section: "What Bluebox Does on Its Own",
              keywords: ["offline", "opensubtitles", "captions"]),
        .init(title: "Download Quality", page: .downloads, section: "Quality", keywords: ["resolution", "1080p", "4k", "720p", "cap"]),
        .init(title: "Largest Episode", page: .downloads, section: "Quality", keywords: ["size", "gb", "cap", "max"]),
        .init(title: "Download Audio", page: .downloads, section: "Quality", keywords: ["language", "dub"]),
        .init(title: "Keep Downloading in the Background", page: .downloads, section: "Downloading", keywords: ["background", "battery", "torrent", "lock"], phoneOnly: true),
        .init(title: "Keep Screen Awake While Downloading", page: .downloads, section: "Downloading", keywords: ["sleep", "lock", "torrent"], phoneOnly: true),
        .init(title: "Always Show in Menu Bar", page: .downloads, section: "", keywords: ["menu bar", "status item", "mac"], macOnly: true),
        // Sources
        // One "Add Source…" menu adds folders, Jellyfin, Emby, Plex and WebDAV (no folders on Apple TV).
        .init(title: "Add Source", page: .sources, section: "Sources",
              keywords: ["add folder", "local", "files", "media server", "watched sync", "jellyfin", "emby", "plex", "plex.tv", "token",
                         "webdav", "nas", "network share", "nextcloud", "synology", "dav"]),
        .init(title: "Send Sources from iPhone", page: .sources, section: "Sources", keywords: ["phone", "servers", "add-ons", "plex", "jellyfin", "pair"],
              tvOnly: true),
        .init(title: "Folders on Apple TV", page: .sources, section: "Sources", keywords: ["files", "torrent", "local"], tvOnly: true),
        .init(title: "SMB Shares", page: .sources, section: "Sources", keywords: ["samba", "windows share", "cifs", "nas", "network share", "connect to server"], notTV: true),
        .init(title: "Open Movies", page: .sources, section: "Sources", keywords: ["blender", "creative commons"]),
        .init(title: "Test All Sources", page: .sources, section: "Sources", keywords: ["connection"]),
        .init(title: "Add Link", page: .sources, section: "Direct Links", keywords: ["url", "hls", "m3u8", "mp4"]),
        .init(title: "Match to Catalog by Title", page: .sources, section: "Direct Links", keywords: ["add link", "match", "catalog", "poster"]),
        .init(title: "Add Torrent", page: .sources, section: "Your Torrents", keywords: ["magnet", ".torrent"]),
        .init(title: "Debrid Library", page: .sources, section: "Debrid Library", keywords: ["real-debrid", "premiumize", "alldebrid", "torbox", "debridlink", "cloud", "saved"]),
        // Catalog & Ratings
        .init(title: "TMDB Token", page: .catalog, section: "Catalog", keywords: ["api key", "themoviedb", "metadata", "sample"]),
        .init(title: "OMDb API Key", page: .catalog, section: "Ratings", keywords: ["imdb", "rotten tomatoes", "metacritic"]),
        .init(title: "MDBList", page: .catalog, section: "External Lists",
              keywords: ["mdblist", "api key", "custom lists", "external lists", "lists", "home rows", "trakt"]),
        // Features (the profile's)
        .init(title: "Statistics", page: .profileFeatures, section: "", keywords: ["my bluebox", "year in bluebox", "hours watched", "stats", "history", "privacy"]),
        .init(title: "My Bluebox", page: .profileFeatures, section: "", keywords: ["statistics", "year in bluebox", "hours watched", "stats"]),
        .init(title: "Wrapped", page: .profileFeatures, section: "", keywords: ["my bluebox wrapped", "year in review", "story", "share", "statistics"]),
        .init(title: "Spoiler Guard", page: .profileFeatures, section: "", keywords: ["spoilers", "blur", "synopsis", "hide", "privacy"]),
        .init(title: "Personal Recommendations", page: .profileFeatures, section: "", keywords: ["top picks", "because you watched", "explore", "algorithm", "taste", "rows based on your taste", "personalised", "personalized", "recommendations", "privacy"]),
        .init(title: "Minimum Rating for Picks", page: .profileFeatures, section: "", keywords: ["rating", "stars", "quality", "recommendations", "top picks", "explore"]),
        // Home Layout (the profile's)
        .init(title: "Home Layout", page: .homeLayout, section: "Rows",
              keywords: ["home", "rows", "order", "reorder", "hide", "show", "customize", "customise", "layout", "shelves", "rename", "reset"]),
        // Hidden Titles (the profile's)
        .init(title: "Hidden Titles", page: .hiddenTitles, section: "Not Interested", keywords: ["not interested", "hide", "unhide", "restore", "recommendations"]),
        // Privacy & Features
        .init(title: "What Bluebox's AI Does", page: .privacy, section: "AI", keywords: ["ai", "artificial intelligence", "machine learning", "privacy", "transparency", "on device"]),
        .init(title: "Offer to Generate Subtitles", page: .privacy, section: "AI",
              keywords: ["ai", "generate", "transcribe", "speech", "translate", "audio", "captions", "subtitles"]),
        .init(title: "Allow Whisper", page: .privacy, section: "AI", keywords: ["ai", "whisper", "openai", "speech", "model", "languages"]),
        .init(title: "Whisper Model", page: .privacy, section: "AI", keywords: ["ai", "whisper", "speech", "model", "download", "delete", "storage"]),
        .init(title: "Sync to the Audio", page: .privacy, section: "AI", keywords: ["ai", "subtitle timing", "sync", "speech", "out of sync"]),
        .init(title: "Release Alerts", page: .privacy, section: "Your Account", keywords: ["notify", "notifications", "my list", "available", "digital release", "debrid", "cached"]),
        .init(title: "What Smart Downloads Does on Its Own", page: .privacy, section: "Your Account", keywords: ["delete", "smart downloads", "other devices"]),
        .init(title: "Downloads Live Activity", page: .privacy, section: "This Device", keywords: ["lock screen", "dynamic island"], phoneOnly: true),
        .init(title: "Allow Remote Control of This Device", page: .privacy, section: "This Device", keywords: ["remote", "control", "realtime"]),
        .init(title: "Use This Device as a Remote", page: .privacy, section: "This Device", keywords: ["remote", "control", "iphone"], notTV: true),
        .init(title: "Request Site", page: .privacy, section: "This Device", keywords: ["holyarrs", "requests", "iphone", "remote"], phoneOnly: true, notTV: true),
        .init(title: "Save Search History", page: .privacy, section: "Search", keywords: ["recent searches", "history", "privacy", "pause"]),
        .init(title: "Clear Search History", page: .privacy, section: "Search", keywords: ["recent searches", "history", "delete"]),
        // Notifications
        .init(title: "New Episodes", page: .notifications, section: "New Episodes", keywords: ["alerts", "notify", "push", "series"]),
        .init(title: "Download New Episodes Automatically", page: .notifications, section: "New Episodes", keywords: ["auto download", "series", "offline"]),
        // Storage
        .init(title: "Clear Artwork", page: .storage, section: "Caches", keywords: ["images", "posters", "cache"]),
        .init(title: "Clear Catalog Data", page: .storage, section: "Caches", keywords: ["metadata", "cache"]),
        .init(title: "Clear Downloaded Subtitles", page: .storage, section: "Caches", keywords: ["cache"]),
        .init(title: "Clear All Caches", page: .storage, section: "Caches", keywords: ["space", "storage"]),
        .init(title: "Clear Search History", page: .storage, section: "History", keywords: ["recent searches", "privacy"]),
        .init(title: "Reset All Settings", page: .storage, section: "Reset", keywords: ["defaults", "factory"]),
        .init(title: "Erase All Data", page: .storage, section: "Reset", keywords: ["reset app", "factory", "wipe", "delete everything", "start over"]),
        // Advanced
        .init(title: "Finish Setup", page: .advanced, section: "Advanced", keywords: ["welcome", "onboarding", "checklist"]),
        .init(title: "Torrent Diagnostics", page: .advanced, section: "Diagnostics", keywords: ["peers", "debug", "metrics"]),
        .init(title: "App Log", page: .advanced, section: "Diagnostics", keywords: ["debug", "logs", "errors", "failures", "troubleshooting"]),
        .init(title: "Export Logs", page: .advanced, section: "Diagnostics", keywords: ["share", "debug", "bug report"]),
        .init(title: "Play Intro at Launch", page: .advanced, section: "Launch", keywords: ["animation", "ident", "onboarding"]),
        // About
        .init(title: "Version", page: .about, section: "", keywords: ["build"]),
        .init(title: "Check for Updates", page: .about, section: "Updates", keywords: ["update", "new version", "upgrade", "github"]),
        .init(title: "Privacy", page: .about, section: "", keywords: ["data"]),
        .init(title: "Acknowledgements", page: .about, section: "", keywords: ["licenses", "credits", "tmdb", "libtorrent", "vlc", "open source"]),
    ]

    static func isAvailable(_ e: Entry) -> Bool {
        guard SettingsPage.available.contains(e.page) else { return false }  // Apple TV's missing pages
        #if os(tvOS)
        return !e.macOnly && !e.notTV
        #elseif os(iOS)
        return !e.macOnly && !e.tvOnly
        #else
        return !e.phoneOnly && !e.tvOnly
        #endif
    }

    /// Where a docs path leads ("Catalog & Ratings › TMDB Token", as the docs
    /// write it after "Settings ›"): the last part that names a row on this
    /// device, preferring one on the path's page, or else the page itself.
    /// Nil when none of it is a setting here.
    static func resolve(path: String) -> (page: SettingsPage, row: Entry?)? {
        let parts = path.split(separator: "›")
            .map { folded($0.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: CharacterSet(charactersIn: "…")) }
            .filter { !$0.isEmpty }
        let page = parts.first.flatMap { first in SettingsPage.available.first { folded($0.title) == first } }
        for part in parts.reversed() {
            let rows = entries.filter { isAvailable($0) && folded($0.title) == part }
            if let row = rows.first(where: { $0.page == page }) ?? rows.first { return (row.page, row) }
        }
        return page.map { ($0, nil) }
    }

    /// Entries matching every word of `query`, by title first, then by keyword.
    static func search(_ query: String) -> [Entry] {
        let words = folded(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        func haystack(_ e: Entry) -> String { folded(([e.title, e.section, e.page.title] + e.keywords).joined(separator: " ")) }
        let hits = entries.filter { e in isAvailable(e) && words.allSatisfy { haystack(e).contains($0) } }
        // Title matches first, keeping the index order within each group.
        let inTitle = hits.filter { e in words.allSatisfy { folded(e.title).contains($0) } }
        return inTitle + hits.filter { !inTitle.contains($0) }
    }

    /// Lowercased, with the non-breaking hyphen of "Wi‑Fi" (U+2011) and other
    /// dashes as a plain one, so "wi-fi" finds it.
    static func folded(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "\u{2011}", with: "-").replacingOccurrences(of: "\u{2010}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
    }
}
