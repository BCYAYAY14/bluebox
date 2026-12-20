import AuthenticationServices
import CryptoKit
import DesignSystem
import SwiftUI
import Sync

/// Settings › Account & Sync. Signed out, it's a Netflix-style card: set up
/// a server from an access token (or a link from another device), then a
/// username and password; signed in, a Netflix-style Account page.
struct AccountSettingsPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmDisconnect = false
    /// "Enter URL and key instead".
    @State private var manual = false

    var body: some View {
        let account = app.account
        let setupRunning = app.serverSetup.isRunning
        Group {
            if account.isSignedIn {
                AccountScreen(card: false) {
                    AccountOverview()
                    #if os(iOS)
                    SendToAppleTVRow()
                    #endif
                }
            } else {
                AccountScreen {
                    #if os(tvOS)
                    // Keys from an iPhone first: typing them with a remote is the fallback below.
                    KeyHandoffReceiveCard()
                    Hairline()
                    #endif
                    if !account.isConfigured {
                        #if os(tvOS)
                        // Apple TV: the access-token steps open websites, so only
                        // typing a server's URL and key is offered here.
                        if setupRunning {
                            AccountSetupProgressView()
                        } else if manual {
                            AccountManualConnectView(manual: $manual)
                        } else {
                            AccountActionRow(title: "Enter URL and key instead") { manual = true }
                        }
                        #else
                        if setupRunning {
                            AccountSetupProgressView()
                        } else if manual {
                            AccountManualConnectView(manual: $manual)
                        } else {
                            AccountConnectView(manual: $manual).accountRow("Supabase Project")
                        }
                        #endif
                    } else {
                        AccountSignInView().accountRow("Sign In")
                        AccountServerRows(confirmDisconnect: $confirmDisconnect).padding(.top, Spacing.l)
                    }
                    BackupRestoreCard().padding(.top, Spacing.l)
                    TraktRows().padding(.top, Spacing.l)
                    LetterboxdRows().padding(.top, Spacing.l)
                    #if os(iOS)
                    SendToAppleTVRow()
                    #endif
                }
                // Each step starts at the top, rather than where the last one was scrolled to.
                .id("\(account.isConfigured)-\(setupRunning)-\(manual)")
            }
        }
        .animation(Motion.standard(reduceMotion), value: account.isConfigured)
        .animation(Motion.standard(reduceMotion), value: account.isSignedIn)
        .animation(Motion.standard(reduceMotion), value: setupRunning)
        #if DEBUG
        // Screenshots: `-preview-account manual` opens "Enter URL and key instead".
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-preview-account"), args.indices.contains(i + 1), args[i + 1] == "manual" { manual = true }
        }
        #endif
    }
}

/// Sign in with Apple, exchanged for a Supabase session.
struct AppleSignInButton: View {
    @Environment(AppModel.self) private var app
    @Binding var message: String?
    @State private var nonce = ""

    var body: some View {
        SignInWithAppleButton(.signIn) { request in
            nonce = AppleNonce.random()
            request.requestedScopes = [.email]
            request.nonce = AppleNonce.sha256(nonce)
        } onCompletion: { result in
            switch result {
            case .success(let auth):
                guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                      let tokenData = cred.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
                    message = "Apple didn't return a sign-in token."; return
                }
                let raw = nonce
                Task {
                    do { try await app.account.signInWithApple(idToken: token, nonce: raw) }
                    catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                }
            case .failure(let error):
                if (error as? ASAuthorizationError)?.code != .canceled { message = error.localizedDescription }
            }
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: AccountTheme.buttonHeight)
        .accessibilityIdentifier("appleSignInButton")
    }
}

enum AppleNonce {
    static func random(length: Int = 32) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars.randomElement(using: &rng)! })
    }
    static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
