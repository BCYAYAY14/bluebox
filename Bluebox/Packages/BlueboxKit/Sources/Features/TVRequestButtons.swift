#if os(tvOS)
import DesignSystem
import SwiftUI

/// A title can have an add-on listed as a source and still turn up no releases.
struct TVRequestButtons: View {
    @Environment(AppModel.self) private var app
    let title: String
    let layer: Int

    var body: some View {
        if !app.currentProfile.isRestricted {
            ForEach(app.remote.requestPhones) { phone in
                let send = {
                    let offered = app.remote.offerRequest(title, to: phone)
                    app.showToast(AppToast(offered ? "Check your iPhone" : "Open the remote on iPhone"))
                }
                Button(action: send) {
                    HStack {
                        Label("Open on iPhone", systemImage: "iphone")
                        Text(verbatim: phone.name)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .tvRemoteAction("request:\(phone.id)", label: phone.name, layer: layer) { send() }
            }
        }
    }
}
#endif
