import DesignSystem
import Domain
import SwiftUI

/// SetupHost keeps the checklist current for Home and Settings.
@MainActor @Observable
final class SetupStatus {
    static let shared = SetupStatus()
    private(set) var checklist: SetupChecklist?
    /// Pick a Few You Like, from the list.
    var showingTaste = false

    /// Views pass their real Reduce Motion; the default is for tests, which draw no motion.
    func refresh(_ app: AppModel, reduceMotion: Bool = false) async {
        let list = await app.setupChecklist()
        // Animated, so a ticked row, the ring and the card's arrival or
        // departure ease rather than cut.
        withAnimation(Motion.standard(reduceMotion)) { checklist = list }
    }
}

/// On RootView: the welcome flow over everything on a fresh install, the
/// checklist kept current, and its sheets.
struct SetupHost: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var status = SetupStatus.shared
    @State private var showsWelcome = false
    @State private var checked = false

    /// Screenshots: `-welcome-step taste` opens the flow on that step.
    private static var startStep: SetupFlow.Step {
        #if DEBUG
        switch AppModel.reviewValue("-welcome-step") {
        case "returning": return .returning
        case "profile": return .profile
        case "sources": return .sources
        case "taste": return .taste
        case "notifications": return .notifications
        case "done": return .done
        default: return .welcome
        }
        #else
        return .welcome
        #endif
    }

    func body(content: Content) -> some View {
        content
            // Don't let the tab bar keep focus behind the welcome screen.
            .disabled(showsWelcome)
            .accessibilityHidden(showsWelcome)
            .overlay {
                if showsWelcome {
                    WelcomeFlowView(start: Self.startStep) {
                        withAnimation(reduceMotion ? Motion.standard(reduceMotion) : Motion.disappear) { showsWelcome = false }
                        Task { await status.refresh(app, reduceMotion: reduceMotion) }
                    }
                    .remoteModal {}
                    .transition(.opacity)
                    .zIndex(4)
                }
            }
            .task {
                guard !checked else { return }
                checked = true
                showsWelcome = await app.shouldShowWelcome()
            }
            .task(id: app.setupFingerprint) { await status.refresh(app, reduceMotion: reduceMotion) }
            .sheet(isPresented: $status.showingTaste, onDismiss: { Task { await status.refresh(app, reduceMotion: reduceMotion) } }) {
                TasteStep { status.showingTaste = false }
                    .padding(.top, Spacing.xl)
                    #if os(macOS)
                    .frame(minWidth: 520, minHeight: 600)
                    #endif
                    .background(Palette.background)
                    .environment(app)
                    .remoteModal { status.showingTaste = false }
            }
    }
}

/// The rows: done ones ticked and struck through, the rest with their button.
struct SetupChecklistRows: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettingsPage) private var openSettingsPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let checklist: SetupChecklist
    /// Settings already has a navigation stack, so push the step there.
    var openInSettings: ((SetupItem.ID) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(checklist.items) { item in
                HStack(spacing: Spacing.s) {
                    Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(item.done ? Palette.brand : Palette.textTertiary)
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                    Text(ui: item.title)
                        .font(.subheadline)
                        .foregroundStyle(item.done ? Palette.textTertiary : Palette.textPrimary)
                        .strikethrough(item.done)
                    Spacer(minLength: 0)
                    if !item.done {
                        Button { open(item.id) } label: { Text(ui: item.id == .sync ? "Set Up" : item.id == .profile ? "Edit" : "Add") }
                            .buttonStyle(TextActionStyle())
                            .accessibilityIdentifier("setup.\(item.id.rawValue)")
                            .transition(Motion.pop(reduceMotion))
                    }
                }
                .frame(minHeight: 36)
                .accessibilityElement(children: .combine)
                .accessibilityValue(item.done ? Text("Done") : Text(""))
            }
        }
    }

    private func open(_ id: SetupItem.ID) {
        if let openInSettings { openInSettings(id); return }
        switch id {
        case .profile: openSettingsPage(route: .editProfile(app.currentProfileID))
        case .taste: SetupStatus.shared.showingTaste = true
        case .catalog: openSettingsPage(.catalog)
        case .streams: openSettingsPage(.torrents)
        case .sync: openSettingsPage(.account)
        }
    }
}

/// How far along, as a ring.
struct SetupRing: View {
    let done: Int
    let total: Int
    var body: some View {
        ZStack {
            Circle().stroke(Palette.edge, lineWidth: 3)
            Circle().trim(from: 0, to: total == 0 ? 0 : CGFloat(done) / CGFloat(total))
                .stroke(Palette.brand, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 24, height: 24)
        .animation(Motion.progress, value: done)
        .accessibilityHidden(true)
    }
}

/// Closing the card keeps it off Home even if setup is incomplete.
struct SetupChecklistCard: View {
    @AppStorage(SetupFlow.cardClosedKey) private var closed = false
    @State private var status = SetupStatus.shared
    let close: () -> Void

    var body: some View {
        if !closed, let checklist = status.checklist, !checklist.isComplete {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(spacing: Spacing.s) {
                    SetupRing(done: checklist.doneCount, total: checklist.items.count)
                    Text("Finish Setting Up · \(checklist.doneCount) of \(checklist.items.count)")
                        .font(.headline)
                        .contentTransition(.numericText())
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .padding(.trailing, -Spacing.m)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("setupChecklistClose")
                }
                SetupChecklistRows(checklist: checklist)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.xs)
            .padding(.bottom, Spacing.m)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.edge))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("setupChecklist")
            .transition(.opacity)
        }
    }

    /// Whether Home shows the card: after the welcome flow (or on a device
    /// set up before it), until it's closed. Hidden in UI tests unless
    /// `-setup-checklist` asks for it.
    static func isShown(closed: Bool) -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard !closed else { return false }
        return !args.contains("-ui-testing") || args.contains("-setup-checklist")
    }
}

/// The checklist is still available on demand in Advanced settings.
struct SetupChecklistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var status = SetupStatus.shared
    @State private var destination: SetupItem.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                if let c = status.checklist { SetupRing(done: c.doneCount, total: c.items.count) }
                Text("Finish Setting Up").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .buttonStyle(TextActionStyle())
                    .keyboardShortcut(.cancelAction)
            }
            if let c = status.checklist {
                SetupChecklistRows(checklist: c, openInSettings: { destination = $0 })
            }
        }
        .padding(Spacing.xl)
        .frame(maxWidth: 560)
        .background(Palette.chrome)
        .task { await status.refresh(app, reduceMotion: reduceMotion) }
        .navigationDestination(item: $destination) { step in
            Group {
                switch step {
                case .profile: SettingsRouteView(route: .editProfile(app.currentProfileID))
                case .taste: TasteStep { destination = nil }
                case .catalog: SettingsPageView(page: .catalog)
                case .streams: SettingsPageView(page: .torrents)
                case .sync: SettingsPageView(page: .account)
                }
            }
            .modifier(SettingsDetailBack())
        }
    }
}
