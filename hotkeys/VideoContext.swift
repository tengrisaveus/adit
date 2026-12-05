import AppKit

/// Where the word under the pointer is being read: a video (card gets the
/// screenshot and the spoken sentence) or a page / document (card gets the
/// page's link instead). Decided from the window under the pointer:
///   - an app on the video app list (Settings ▸ Advanced) → video;
///   - a browser → video if the page shows a big <video> (asked through
///     Apple Events), else by the site (YouTube, Netflix…);
///   - anything else → reading.
/// Settings ▸ Advanced can fix it to always video or always reading.
struct VideoContext {
    var isVideo: Bool
    var appName: String?
    /// The page, when the word is in a browser.
    var url = ""
    var title = ""

    /// Video players Adit knows; the user's list starts from these.
    static let defaultVideoApps = [
        "com.colliderli.iina", "com.apple.TV", "com.apple.QuickTimePlayerX", "org.videolan.vlc",
        "io.mpv", "com.firecore.infuse", "tv.plex.desktop", "com.westbridge.stremio5-mac",
        "com.nuvio.media.desktop", "com.nakiostudio.uhf.ios", "com.builtbyboard.iptvplayerzero",
    ]

    /// Sites that are video even when the page cannot be asked.
    static let videoSites = [
        "youtube.com", "youtu.be", "netflix.com", "primevideo.com", "disneyplus.com", "max.com",
        "hbomax.com", "tv.apple.com", "vimeo.com", "twitch.tv", "dailymotion.com", "crunchyroll.com",
        "mubi.com", "raiplay.it", "paramountplus.com", "hulu.com", "bilibili.com", "nebula.tv",
    ]

    private enum Browser { case safari, chromium(String) }

    private static let browsers: [String: Browser] = [
        "com.apple.Safari": .safari, "com.apple.SafariTechnologyPreview": .safari,
        "com.google.Chrome": .chromium("Google Chrome"), "com.microsoft.edgemac": .chromium("Microsoft Edge"),
        "com.brave.Browser": .chromium("Brave Browser"), "company.thebrowser.Browser": .chromium("Arc"),
        "com.vivaldi.Vivaldi": .chromium("Vivaldi"), "com.operasoftware.Opera": .chromium("Opera"),
    ]

    /// The window under the pointer: front to back, normal windows, not ours.
    static func windowUnderPointer() -> (app: NSRunningApplication, title: String)? {
        let mouse = NSEvent.mouseLocation
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let point = CGPoint(x: mouse.x, y: mainHeight - mouse.y)  // window list: top-left origin
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo), bounds.contains(point),
                  let app = NSRunningApplication(processIdentifier: pid) else { continue }
            return (app, info[kCGWindowName as String] as? String ?? "")
        }
        return nil
    }

    static func detect() -> VideoContext {
        detect(windowUnderPointer())
    }

    static func detect(_ window: (app: NSRunningApplication, title: String)?) -> VideoContext {
        let app = window?.app ?? NSWorkspace.shared.frontmostApplication
        let id = app?.bundleIdentifier ?? ""
        var context = VideoContext(isVideo: false, appName: app?.localizedName)
        if let browser = browsers[id] {
            let page = ask(browser)
            context.url = page.url
            context.title = page.title
            context.isVideo = page.hasVideo ?? isVideoSite(page.url.isEmpty ? (window?.title ?? "") : page.url)
        } else if id == "org.mozilla.firefox" {
            // Firefox cannot be asked; its window title names the site.
            context.isVideo = isVideoSite(window?.title ?? "")
        } else {
            context.isVideo = Settings.shared.videoApps.contains(id)
        }
        switch Settings.shared.cardMode {
        case "video": context.isVideo = true
        case "reading": context.isVideo = false
        default: break
        }
        return context
    }

    static func isVideoSite(_ text: String) -> Bool {
        let lower = text.lowercased()
        if let host = URL(string: lower)?.host {
            return videoSites.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        // A window title: "… - YouTube", "Netflix"
        return ["youtube", "netflix", "prime video", "disney+", "vimeo", "twitch", "crunchyroll"].contains { lower.contains($0) }
    }

    /// The front tab's address and title, and whether it shows a video big
    /// enough to be watched (nil: the page could not be asked, e.g. "Allow
    /// JavaScript from Apple Events" is off).
    private static func ask(_ browser: Browser) -> (url: String, title: String, hasVideo: Bool?) {
        // Paused videos count; tiny previews and ads do not. Players inside
        // frames (embedded YouTube) are seen as big iframes from player sites.
        let page = """
        (function () {
          var area = innerWidth * innerHeight, seen = function (r) { return r.bottom > 0 && r.top < innerHeight && r.width * r.height > area * 0.12; };
          var videos = [].slice.call(document.querySelectorAll('video')).some(function (v) { return seen(v.getBoundingClientRect()); });
          var frames = [].slice.call(document.querySelectorAll('iframe')).some(function (f) {
            return /youtube|vimeo|dailymotion|player|embed/i.test(f.src || '') && seen(f.getBoundingClientRect()); });
          return (videos || frames || !!document.fullscreenElement) ? '1' : '0';
        })()
        """
        let script: String
        switch browser {
        case .safari:
            script = """
            function run(argv) {
              var b = Application('Safari'); if (b.windows.length === 0) return '';
              var tab = b.windows[0].currentTab, video = '';
              try { video = b.doJavaScript(argv[0], { in: tab }) || ''; } catch (e) {}
              return [tab.url() || '', tab.name() || '', video].join('\\u001f');
            }
            """
        case .chromium(let name):
            script = """
            function run(argv) {
              var b = Application('\(name)'); if (b.windows.length === 0) return '';
              var tab = b.windows[0].activeTab, video = '';
              try { video = tab.execute({ javascript: argv[0] }) || ''; } catch (e) {}
              return [tab.url() || '', tab.title() || '', video].join('\\u001f');
            }
            """
        }
        let output = SetupModel.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", script, page])
            .trimmingCharacters(in: .newlines)
        let parts = output.components(separatedBy: "\u{1F}") + ["", "", ""]
        let video = parts[2].trimmingCharacters(in: .whitespaces)
        return (parts[0], parts[1], video == "1" ? true : video == "0" ? false : nil)
    }
}
