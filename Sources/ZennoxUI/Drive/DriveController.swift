#if canImport(SwiftUI) && canImport(AuthenticationServices) && canImport(Network)
import Foundation
import Observation
import ZennoxCore

/// Google Drive in the app: sign in through the Picker, import the songs picked, refresh, and
/// disconnect. Only `drive.file` is requested, so Zennox can read only the files the person picks.
@MainActor
@Observable
public final class DriveController {
    public enum Status: Equatable {
        /// This build has no Google OAuth client (CI secret not set).
        case notConfigured
        case disconnected
        case connected(account: String)
        /// Songs are in the library but the grant expired or was revoked (e.g. 7-day Testing-mode expiry).
        case needsSignIn(account: String)
    }

    public private(set) var status: Status = .notConfigured
    public private(set) var isWorking = false
    public private(set) var message: String?
    public var errorMessage: String?

    @ObservationIgnored public let cache: DriveFileCache?
    @ObservationIgnored public var onLibraryChanged: (() -> Void)?
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let clientID: String
    @ObservationIgnored private let clientSecret: String?
    @ObservationIgnored private let tokens: GoogleTokenManager?
    @ObservationIgnored private let drive: GoogleDriveClient?
    @ObservationIgnored private var server: LoopbackRedirectServer?
    @ObservationIgnored private var web: WebSignInSession?

    /// Reads the OAuth client injected at build time (Info.plist keys filled from a CI secret).
    public init(store: LibraryStore, bundle: Bundle = .main, cacheDirectory: URL) {
        self.store = store
        let id = (bundle.object(forInfoDictionaryKey: "ZennoxGoogleClientID") as? String ?? "").trimmingCharacters(in: .whitespaces)
        let secret = (bundle.object(forInfoDictionaryKey: "ZennoxGoogleClientSecret") as? String ?? "").trimmingCharacters(in: .whitespaces)
        clientID = id
        clientSecret = secret.isEmpty ? nil : secret
        guard id.hasSuffix(".apps.googleusercontent.com") else {
            tokens = nil
            drive = nil
            cache = nil
            return
        }
        // Refresh requests do not use the redirect URI; each sign-in passes its own loopback URI.
        let config = GoogleOAuthConfig(clientID: id, clientSecret: clientSecret, redirectURI: "http://127.0.0.1")
        let manager = GoogleTokenManager(config: config, store: KeychainStore(), transport: URLSessionTransport())
        let client = GoogleDriveClient(tokens: manager)
        tokens = manager
        drive = client
        cache = DriveFileCache(directory: cacheDirectory, drive: client)
        Task { await refreshStatus() }
    }

    public func refreshStatus() async {
        guard let tokens else { status = .notConfigured; return }
        guard let source = try? store.source(kind: .googleDrive) else { status = .disconnected; return }
        status = await tokens.hasStoredGrant ? .connected(account: source.displayName) : .needsSignIn(account: source.displayName)
    }

    // MARK: Actions

    /// Opens Google's Picker; the songs picked are added to the library. Used for the first
    /// connection, for "Add Songs…", and to sign in again after the grant expired.
    public func pickSongs() {
        guard let tokens, let drive, !isWorking else { return }
        isWorking = true
        message = "Waiting for Google…"
        Task {
            defer {
                isWorking = false
                server = nil
                web = nil
            }
            do {
                let server = try LoopbackRedirectServer()
                self.server = server
                let port = try await server.start()
                let redirect = "http://127.0.0.1:\(port)/callback"
                let pkce = PKCE.generate()
                let state = GoogleOAuth.randomState()
                let config = GoogleOAuthConfig(clientID: clientID, clientSecret: clientSecret, redirectURI: redirect)
                let web = WebSignInSession()
                self.web = web
                guard web.start(GoogleOAuth.pickerAuthorizationURL(config, state: state, pkce: pkce), onUserCancel: { server.stop() }) else {
                    throw OAuthError.accessDenied("could not open the sign-in window")
                }
                let timeout = Task { try await Task.sleep(nanoseconds: 300_000_000_000); server.stop() }
                defer { timeout.cancel() }
                let callback = try await server.waitForRedirect()
                web.finish()
                server.stop()

                let picked = try GoogleOAuth.parseRedirect(callback, expectedState: state)
                message = "Adding songs…"
                try await tokens.completeSignIn(code: picked.code, verifier: pkce.verifier, redirectURI: redirect)
                let user = try await drive.about()
                let importer = DriveLibraryImporter(store: store, drive: drive)
                let source = try importer.ensureSource(for: user)
                let report = try await importer.importPicked(picked.pickedFileIDs, into: source)
                status = .connected(account: user.email ?? user.displayName ?? "Google Drive")
                message = Self.summary(report)
                onLibraryChanged?()
            } catch is CancellationError {
                message = nil
            } catch OAuthError.accessDenied {
                message = "Google sign-in was cancelled."
            } catch {
                errorMessage = Self.describe(error)
                message = nil
            }
        }
    }

    public func cancelSignIn() {
        web?.finish()
        server?.stop()
    }

    /// Re-checks every Drive song: edited files are re-read, trashed ones marked missing,
    /// deleted or no-longer-shared ones marked inaccessible. Nothing is removed.
    public func refresh() {
        guard let drive, !isWorking, let source = try? store.source(kind: .googleDrive) else { return }
        isWorking = true
        message = "Checking Google Drive…"
        Task {
            defer { isWorking = false }
            do {
                let report = try await DriveLibraryImporter(store: store, drive: drive).refresh(source.id)
                var parts: [String] = []
                if report.updated > 0 { parts.append("\(report.updated) updated") }
                if report.missing > 0 { parts.append("\(report.missing) in Drive trash") }
                if report.inaccessible > 0 { parts.append("\(report.inaccessible) no longer available") }
                message = parts.isEmpty ? "Google Drive songs are up to date" : parts.joined(separator: " · ")
                onLibraryChanged?()
            } catch OAuthError.invalidGrant, OAuthError.notSignedIn {
                status = .needsSignIn(account: source.displayName)
                message = "Sign in to Google again to keep using your Drive songs."
            } catch {
                errorMessage = Self.describe(error)
                message = nil
            }
        }
    }

    /// Revokes Zennox's access at Google, removes the Drive songs from the library (with their
    /// favorites and playlist entries) and deletes cached copies. Files in Drive are untouched.
    public func disconnect() {
        guard let tokens, !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            await tokens.signOut(revoke: true)
            if let source = try? store.source(kind: .googleDrive) { try? store.removeSource(source.id) }
            try? await cache?.clear()
            status = .disconnected
            message = "Disconnected from Google Drive"
            onLibraryChanged?()
        }
    }

    static func summary(_ r: DriveImportReport) -> String {
        var parts: [String] = []
        if r.added > 0 { parts.append("\(r.added) added") }
        if r.updated > 0 { parts.append("\(r.updated) already in library") }
        if r.skipped > 0 { parts.append("\(r.skipped) not audio") }
        if r.unavailable > 0 { parts.append("\(r.unavailable) unavailable") }
        return parts.isEmpty ? "No songs picked" : parts.joined(separator: " · ")
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case OAuthError.invalidGrant: return "Google sign-in expired. Please sign in again."
        case OAuthError.stateMismatch: return "The sign-in response didn’t match this request, so it was ignored."
        case DriveError.rateLimited: return "Google Drive is busy. Try again in a minute."
        case DriveError.unauthorized: return "Google Drive refused access. Please sign in again."
        case is KeychainStore.Failure: return "Couldn’t save the Google sign-in to the Keychain."
        default: return LogRedactor.redact(error.localizedDescription)
        }
    }
}
#endif
