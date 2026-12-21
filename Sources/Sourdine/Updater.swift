import AppKit
import Observation
import SourdineCore

/// Automatic updates from GitHub releases (SECURITY.md).
///
/// At launch (after 10 s) and once a day: ask GitHub for the latest release. If it is newer,
/// download Sourdine-<v>.zip and its .sig from GitHub's hosts only, check the Ed25519 signature,
/// unpack, check the app inside, swap it in place of the running bundle, then offer a restart.
/// The restart is always the person's choice.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, downloading
        case ready(String)
    }

    private(set) var state: State = .idle

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let lastCheckKey = "lastUpdateCheck"
    @ObservationIgnored private let guardDelegate = RedirectGuard()
    @ObservationIgnored private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 600
        c.httpAdditionalHeaders = ["User-Agent": "Sourdine/\(Model.version)"]
        return URLSession(configuration: c, delegate: guardDelegate, delegateQueue: nil)
    }()

    /// Only a real Sourdine.app updates itself (not a build run from a terminal).
    private var canSelfUpdate: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier == UpdateCheck.bundleIdentifier
    }

    func start() {
        guard canSelfUpdate, timer == nil else { return }
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            self.check(manual: false)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfDue() }
        }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        if Date().timeIntervalSince1970 - last >= 86_400 { check(manual: false) }
    }

    func check(manual: Bool) {
        switch state {
        case .checking, .downloading:
            return
        case .ready(let v):
            if manual { say("Sourdine \(v) is ready", "Restart Sourdine to start using it.") }
            return
        case .idle:
            break
        }
        guard canSelfUpdate else {
            if manual { say("Updates aren't available here", "Only Sourdine.app installed in a folder like Applications can update itself.") }
            return
        }
        state = .checking
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        Task {
            do {
                var request = URLRequest(url: UpdateCheck.latestReleaseURL)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let release = UpdateCheck.parseLatest(data),
                      UpdateCheck.isNewer(release.version, than: Model.version) else {
                    state = .idle
                    if manual { say("Sourdine is up to date", "You have the latest version, \(Model.version).") }
                    return
                }
                state = .downloading
                let staged = try await download(release)
                installWhenIdle(staged, version: release.version, manual: manual)
            } catch {
                state = .idle
                if manual {
                    let text = (error as? LocalizedError)?.errorDescription ?? "Sourdine couldn't reach GitHub. Check your connection and try again."
                    say("Update not installed", text)
                }
            }
        }
    }

    /// Downloads, verifies and unpacks next to the running app (same volume, so the swap is a rename).
    private func download(_ release: UpdateCheck.Release) async throws -> URL {
        let bundle = Bundle.main.bundleURL
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: bundle, create: true)
        do {
            let (sigData, sigResponse) = try await session.data(from: release.signatureURL)
            guard (sigResponse as? HTTPURLResponse)?.statusCode == 200, sigData.count <= UpdateCheck.maxSignatureBytes,
                  let signature = String(data: sigData, encoding: .utf8) else { throw UpdateCheck.Failure.badDownload }
            let (tempZip, zipResponse) = try await session.download(from: release.zipURL)
            guard (zipResponse as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateCheck.Failure.badDownload }
            let zip = work.appendingPathComponent("Sourdine-\(release.version).zip")
            try FileManager.default.moveItem(at: tempZip, to: zip)
            return try UpdateCheck.checkDownloaded(zip: zip, signature: signature, expectedVersion: release.version, workFolder: work)
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private func installWhenIdle(_ app: URL, version: String, manual: Bool) {
        let install = { [weak self] in
            guard let self else { return }
            do {
                try self.replaceRunningApp(with: app)
                self.state = .ready(version)
            } catch {
                self.state = .idle
                if manual { self.say("Update not installed", (error as? LocalizedError)?.errorDescription ?? UpdateCheck.Failure.cannotReplace.errorDescription!) }
            }
            try? FileManager.default.removeItem(at: app.deletingLastPathComponent().deletingLastPathComponent())
        }
        install()
    }

    private func replaceRunningApp(with newApp: URL) throws {
        let bundle = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) else {
            throw UpdateCheck.Failure.cannotReplace
        }
        do {
            _ = try FileManager.default.replaceItemAt(bundle, withItemAt: newApp, backupItemName: nil, options: [])
        } catch {
            throw UpdateCheck.Failure.cannotReplace
        }
    }

    /// Opens the new version once this process has quit.
    func restart() {
        guard case .ready = state else { return }
        let path = Bundle.main.bundleURL.path
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }

    private func say(_ title: String, _ message: String) {
        Model.shared.notice = "\(title). \(message)"
    }
}

/// Every redirect must stay on HTTPS and on GitHub's download hosts.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, UpdateCheck.isAllowedDownload(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}
