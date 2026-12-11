#if os(macOS)
import AppKit
import SwiftUI

/// The player's window on the Mac: full-screen state, Esc, and the pointer.
///
/// Esc follows every Mac video app: in full screen it only leaves full screen;
/// in a window it closes the player. It's handled with a local key monitor
/// scoped to the player's own window, because SwiftUI's `onKeyPress` only sees
/// keys while the video has focus and AppKit's own Esc handling in full screen
/// would otherwise run as well (closing the player *and* leaving full screen).
@MainActor
@Observable
final class PlayerWindowModel {
    private(set) var isFullScreen = false
    /// True during the full-screen animation; toggling again then would bounce.
    private(set) var isTransitioning = false {
        didSet { if isTransitioning { transitionStarted = .now } }
    }
    /// A transition that never reports its end (it failed) stops blocking after 3 s.
    @ObservationIgnored private var transitionStarted = Date.distantPast
    private var isAnimating: Bool {
        if isTransitioning, Date.now.timeIntervalSince(transitionStarted) > 3 {
            isTransitioning = false
            isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        }
        return isTransitioning
    }
    @ObservationIgnored private weak var window: NSWindow?
    /// The player put the window in full screen, so leaving the player restores it.
    @ObservationIgnored private var enteredByPlayer = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var keyMonitor: Any?
    /// Esc in a window (not full screen), or ⌘W: close the player.
    @ObservationIgnored var onEscapeInWindow: () -> Void = {}
    /// Esc with a card open: closes the card (returns true) before full screen is left.
    @ObservationIgnored var onEscapeWithCard: () -> Bool = { false }
    /// The window is closing (the red button): the player must stop with it.
    @ObservationIgnored var onWindowClose: () -> Void = {}
    /// Return/Enter: triggers an active Skip Intro / Next Episode pill while
    /// blocking Return from reaching the hidden library underneath.
    @ObservationIgnored var onReturnInWindow: () -> Void = {}
    /// True while the player closes: Esc and F then do nothing, so full screen
    /// isn't entered again (or left twice) as the close leaves it.
    @ObservationIgnored var isClosing: () -> Bool = { false }

    func attach(_ window: NSWindow?) {
        guard let window, window !== self.window else { return }
        detachObservers()
        self.window = window
        isFullScreen = window.styleMask.contains(.fullScreen)
        let center = NotificationCenter.default
        let events: [(Notification.Name, @MainActor (PlayerWindowModel) -> Void)] = [
            // However it was entered (button, F, double-click, ⌃⌘F, the green button),
            // full screen that started during playback ends with it.
            (NSWindow.willEnterFullScreenNotification, { $0.isTransitioning = true; $0.enteredByPlayer = true }),
            (NSWindow.didEnterFullScreenNotification, { $0.isTransitioning = false; $0.isFullScreen = true }),
            (NSWindow.willExitFullScreenNotification, { $0.isTransitioning = true }),
            (NSWindow.didExitFullScreenNotification, { $0.isTransitioning = false; $0.isFullScreen = false; $0.enteredByPlayer = false }),
        ]
        for (name, apply) in events {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { apply(self) } }
            })
        }
        // The app stays open without windows: a closed window would otherwise leave the video playing.
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onWindowClose() }
        })
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let key = KeyInfo(event)
            let handled = MainActor.assumeIsolated { self?.handle(key) ?? false }
            return handled ? nil : event
        }
    }

    /// The parts of a key event the player needs (NSEvent isn't Sendable).
    private struct KeyInfo: Sendable {
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
        let character: String?
        let isRepeat: Bool
        let windowNumber: Int
        init(_ e: NSEvent) {
            keyCode = e.keyCode
            modifiers = e.modifierFlags.intersection([.command, .option, .control, .shift])
            character = e.charactersIgnoringModifiers?.lowercased()
            isRepeat = e.isARepeat
            windowNumber = e.windowNumber
        }
    }

    private func handle(_ key: KeyInfo) -> Bool {
        guard let window, key.windowNumber == window.windowNumber, window.attachedSheet == nil,
              !(window.firstResponder is NSText) else { return false }  // let a text field cancel itself first
        if key.modifiers == .command, key.character == "w" {
            onEscapeInWindow()  // ⌘W closes the player, not the app's only window
            return true
        }
        guard key.modifiers.isEmpty, !key.isRepeat else { return false }
        if key.keyCode == 53 { escape(); return true }  // Esc
        // Return: trigger active Skip pill if any, and swallow so the library
        // under the player doesn't start a second video.
        if key.keyCode == 36 || key.keyCode == 76 { onReturnInWindow(); return true }
        if key.character == "f" { toggleFullScreen(); return true }
        return false
    }

    /// Closing: leaves the full screen the player entered and returns once the
    /// window is back (or after `limit`), so the player then fades out over a
    /// window at its own size. Leaving it in `detach` instead ran the window's
    /// animation as the player faded, or straight after over the library.
    func leaveFullScreenForClosing(limit: Duration = .seconds(2)) async {
        guard enteredByPlayer, let window, isFullScreen, !isAnimating else { return }
        window.toggleFullScreen(nil)
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        // `isTransitioning` turns on with willExit, a moment after the toggle.
        while clock.now < deadline, isFullScreen || isTransitioning {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Leaves full screen if the player entered it, and stops listening.
    func detach() {
        if enteredByPlayer, let window {
            if isTransitioning, !isFullScreen {
                // Still animating into full screen: leave once it gets there.
                let box = ObserverBox()
                box.token = NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window,
                                                                   queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        if let token = box.token { NotificationCenter.default.removeObserver(token) }
                        box.token = nil
                        window?.toggleFullScreen(nil)
                    }
                }
            } else if isFullScreen, !isTransitioning {
                window.toggleFullScreen(nil)
            }
        }
        enteredByPlayer = false
        detachObservers()
        NSCursor.setHiddenUntilMouseMoves(false)
        window = nil
    }

    func toggleFullScreen() {
        guard let window, !isAnimating, !isClosing() else { return }
        window.toggleFullScreen(nil)
    }

    func escape() {
        if isAnimating || isClosing() { return }  // a second Esc mid-animation would bounce back
        if onEscapeWithCard() { return }  // a card first, then full screen, then the player
        if isFullScreen { toggleFullScreen() } else { onEscapeInWindow() }
    }

    /// Hides the pointer over the video until it moves (when controls hide).
    func hidePointer() {
        guard let window, window.isKeyWindow, window.frame.contains(NSEvent.mouseLocation) else { return }
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private func detachObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

/// Holds a one-shot notification token for its own handler.
private final class ObserverBox: @unchecked Sendable {
    var token: NSObjectProtocol?
}

/// Reports the NSWindow a view lives in.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let v = ReaderView()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: ReaderView, context: Context) { nsView.onWindow = onWindow }

    final class ReaderView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
#endif
