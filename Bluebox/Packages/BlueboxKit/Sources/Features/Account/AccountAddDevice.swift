import CoreImage
import CoreImage.CIFilterBuiltins
import DesignSystem
import SwiftUI
import Sync

/// Signed in: a QR code and a link that connect another device to the same
/// server, so it goes straight to Sign In. They carry only the server's
/// address and its publishable key, which are public by design.
struct AccountAddDeviceRows: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if let link = app.account.connectLink {
            AccountSectionHeader(title: "Add Another Device")
            Hairline()
            let layout = sizeClass == .compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.l))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.xl))
            let qrSize: CGFloat = {
                #if os(tvOS)
                240
                #else
                168
                #endif
            }()
            layout {
                AccountQRCode(text: link.absoluteString)
                    .frame(width: qrSize, height: qrSize)
                    .accessibilityLabel("QR code for this server's link")
                    .accessibilityIdentifier("connectQRCode")
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(instructions)
                        .font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    #if !os(tvOS)
                    CopyButton("Copy Link", text: link.absoluteString)
                        .accessibilityIdentifier("copyConnectLinkButton")
                    #endif
                    Text("The link holds only your server's address and its public key: no password or token.")
                        .font(.footnote)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, Spacing.l)
            Hairline()
        }
    }

    private var instructions: String {
        "On an iPhone or iPad, point the Camera at this code. On a Mac, copy the link and open it there, or paste it into Settings › Account. Then sign in with your username and password."
    }
}

/// A QR code drawn crisp at any size, black on a white tile with a 4-module quiet zone.
struct AccountQRCode: View {
    let text: String
    @State private var rendered: CGImage?
    private static let context = CIContext()

    var body: some View {
        Group {
            if let image = rendered ?? Self.image(for: text) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "qrcode").resizable().scaledToFit().foregroundStyle(.black)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AccountTheme.fieldRadius, style: .continuous))
        .task(id: text) { rendered = Self.image(for: text) }
    }

    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // ISO/IEC 18004 requires a 4-module white quiet zone around the symbol.
        let paddedRect = output.extent.insetBy(dx: -4, dy: -4)
        let padded = output.composited(over: CIImage(color: .white).cropped(to: paddedRect))
        return context.createCGImage(padded, from: paddedRect)
    }
}
