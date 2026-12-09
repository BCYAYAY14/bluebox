import Downloads
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import IOKit.ps
#endif

/// Feeds the download window (Settings › Downloads › Download Window) what
/// it needs: whether the device is on power, and the clock, so overnight
/// downloads start at 1 am. iOS reads the battery state and hears when it
/// changes; the Mac reads its power source. Both look again every minute,
/// but only while something waits on that look: a queued download, or one
/// that stopped for space. With nothing to download it stays quiet.
@MainActor
final class DownloadPowerMonitor {
    static let shared = DownloadPowerMonitor()
    private var manager: DownloadManager?
    private var ticker: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    func start(manager: DownloadManager) {
        guard self.manager == nil else { return }
        self.manager = manager
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        observer = NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated { manager.setCharging(Self.isCharging) }
        }
        #endif
        manager.setCharging(Self.isCharging)
        downloadsChanged(manager.all(), manager: manager)
    }

    /// Starts the minute's look when a download is queued or running (held
    /// ones included) or failed for space, and stops it when none is.
    /// AppModel calls this when downloads change state.
    func downloadsChanged(_ records: [DownloadRecord], manager: DownloadManager) {
        guard manager === self.manager else { return }
        let needed = records.contains { $0.isActive || ($0.isFailed && $0.failedForSpace == true) }
        if !needed {
            ticker?.cancel()
            ticker = nil
        } else if ticker == nil {
            // The Mac hears of no power change while idle: look now, not in a minute.
            manager.setCharging(Self.isCharging)
            ticker = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    manager.setCharging(Self.isCharging)
                    manager.refreshWindow()
                    manager.resumeWhenSpaceReturns()
                }
            }
        }
    }

    /// On mains power. A device that can't tell (a desktop Mac) counts as charging.
    static var isCharging: Bool {
        #if os(iOS)
        switch UIDevice.current.batteryState {
        case .charging, .full: true
        case .unplugged: false
        case .unknown: true  // the simulator
        @unknown default: true
        }
        #elseif os(macOS)
        IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited
        #else
        true
        #endif
    }
}
