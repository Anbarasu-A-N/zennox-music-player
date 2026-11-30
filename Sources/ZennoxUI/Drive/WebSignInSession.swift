#if canImport(SwiftUI) && canImport(AuthenticationServices)
import AuthenticationServices
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Shows Google's sign-in and Picker in the system's secure web sheet (shares the person's
/// existing Google login, cannot be read by the app). The redirect goes to the loopback server,
/// so this session is cancelled by the caller once the redirect arrives.
@MainActor
final class WebSignInSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var onUserCancel: (() -> Void)?

    func start(_ url: URL, onUserCancel: @escaping () -> Void) -> Bool {
        self.onUserCancel = onUserCancel
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { [weak self] _, error in
            // Completes only when the person closes the sheet (the loopback redirect never matches a scheme).
            if error != nil {
                Task { @MainActor in self?.onUserCancel?() }
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        return session.start()
    }

    func finish() {
        onUserCancel = nil
        session?.cancel()
        session = nil
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if canImport(UIKit)
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
            #else
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }
}
#endif
