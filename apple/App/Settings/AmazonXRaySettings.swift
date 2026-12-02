import SwiftUI
import WebKit
import NextupKit

/// Settings → Playback → Amazon X-Ray. Signs the viewer into their own Amazon account so the player
/// can show Prime Video's live X-Ray for shows and newer movies. Beta: it uses Amazon's own
/// undocumented endpoints and may stop working when they change.
struct AmazonXRaySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var signedIn = false
    @State private var showSignIn = false

    var body: some View {
        Form {
            Section {
                if signedIn {
                    Label("Signed in to Amazon", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                    Button("Sign Out", role: .destructive) {
                        AmazonXRayClient.shared.signOut(model.secrets)
                        signedIn = false
                    }
                } else {
                    Button("Sign In to Amazon") { showSignIn = true }
                }
            } footer: {
                Text("Shows Prime Video's X-Ray — who is in each scene — for titles on your Amazon account, including TV episodes. Your sign-in stays on this device and is never synced or shared. Beta: this uses Amazon's own X-Ray and can break when Amazon changes it.")
            }
        }
        .navigationTitle("Amazon X-Ray")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSignIn) { signInSheet }
        #else
        .sheet(isPresented: $showSignIn) { signInSheet.frame(width: 480, height: 640) }
        #endif
        .onAppear { signedIn = AmazonXRayClient.shared.isSignedIn(model.secrets) }
    }

    private var signInSheet: some View {
        AmazonSignIn { cookie in
            AmazonXRayClient.shared.signIn(cookie: cookie, into: model.secrets)
            signedIn = true
            showSignIn = false
        } onCancel: {
            showSignIn = false
        }
    }
}

/// An Amazon sign-in page in a web view. When the viewer is signed in (the auth cookie appears), it
/// hands back the `Cookie:` header for the X-Ray requests. It only ever reads amazon.com cookies from
/// this web view, and nothing is sent anywhere else.
struct AmazonSignIn: View {
    let onSignedIn: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            AmazonWebView(onSignedIn: onSignedIn)
                .ignoresSafeArea()
                .navigationTitle("Sign In to Amazon")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { onCancel() }
                    }
                }
        }
    }
}

#if os(iOS)
private struct AmazonWebView: UIViewRepresentable {
    let onSignedIn: (String) -> Void
    func makeCoordinator() -> AmazonWebCoordinator { AmazonWebCoordinator(onSignedIn: onSignedIn) }
    func makeUIView(context: Context) -> WKWebView { context.coordinator.makeWebView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct AmazonWebView: NSViewRepresentable {
    let onSignedIn: (String) -> Void
    func makeCoordinator() -> AmazonWebCoordinator { AmazonWebCoordinator(onSignedIn: onSignedIn) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeWebView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

@MainActor
final class AmazonWebCoordinator: NSObject, WKNavigationDelegate {
    private let onSignedIn: (String) -> Void
    private var done = false

    init(onSignedIn: @escaping (String) -> Void) {
        self.onSignedIn = onSignedIn
    }

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        // A fresh, private store, so the sign-in isn't mixed with anything else and clears on sign-out.
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        webView.load(URLRequest(url: URL(string: "https://www.amazon.com/gp/sign-in.html")!))
        return webView
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        checkCookies(webView)
    }

    /// Signed in once Amazon has set its auth cookie (`at-main`).
    private func checkCookies(_ webView: WKWebView) {
        guard !done else { return }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            let amazon = cookies.filter { $0.domain.contains("amazon.") }
            guard amazon.contains(where: { $0.name == "at-main" || $0.name == "at-acbus" }),
                  amazon.contains(where: { $0.name.hasPrefix("session-id") }) else { return }
            let header = amazon.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            self?.done = true
            self?.onSignedIn(header)
        }
    }
}
