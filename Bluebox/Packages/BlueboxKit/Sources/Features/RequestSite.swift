import DesignSystem
import Foundation
import SwiftUI

enum RequestSite {
    static let key = "bluebox.requestSite"

    static func url(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

#if os(iOS)
import UIKit

struct RequestSiteField: View {
    @AppStorage(RequestSite.key) private var site = ""
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Request Site")
            TextField("https://…", text: $draft)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onAppear { draft = site }
                .onChange(of: draft) { _, text in site = RequestSite.url(text)?.absoluteString ?? "" }
            if !draft.isEmpty && site.isEmpty {
                Text("Enter a web address without credentials or query parameters.").foregroundStyle(Palette.warning)
            }
            Text("Open this TV’s remote to receive titles. Confirm on your iPhone before opening the site.")
                .font(.footnote).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// A message can suggest text, never a destination or a request submission.
struct RequestSitePrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @AppStorage(RequestSite.key) private var site = ""

    func body(content: Content) -> some View {
        content.alert("Open Request Site?", isPresented: Binding(
            get: { app.remote.requestedTitle != nil && !app.currentProfile.isRestricted },
            set: { if !$0 { app.remote.requestedTitle = nil } }
        ), presenting: app.remote.requestedTitle) { title in
            Button("Copy Title and Open") {
                guard let url = RequestSite.url(site), !app.currentProfile.isRestricted else { return }
                UIPasteboard.general.string = title
                openURL(url)
            }
            Button("Cancel", role: .cancel) {}
        } message: { title in
            Text(verbatim: title + "\n" + site)
        }
    }
}
#endif
