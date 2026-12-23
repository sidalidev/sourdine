import AppKit
import AVFoundation
import Observation
import ServiceManagement
import SourdineCore

/// What the interface shows. The work happens in Guard, on its own queue.
@MainActor
@Observable
final class Model {
    static let shared = Model()
    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    enum Page: Equatable { case main, history, app(Guard.Row) }

    var page = Page.main
    private(set) var state = Guard.Snapshot()
    var notice: String?
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var alertSound = UserDefaults.standard.object(forKey: "alertSound") as? Bool ?? true {
        didSet { UserDefaults.standard.set(alertSound, forKey: "alertSound") }
    }
    private(set) var installing = false

    @ObservationIgnored private let watcher = Guard()
    @ObservationIgnored private lazy var alerts = AlertWindow(model: self)
    @ObservationIgnored private var announced: Set<String> = []

    /// Real use. Previews and screenshots only call `show`.
    func start() {
        watcher.onChange = { [weak self] in self?.show($0, live: true) }
        watcher.start()
        Updater.shared.start()
        openAtLoginTheFirstTime()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Model.shared.watcher.stop() }
        }
    }

    /// A guard that doesn't start with the Mac guards nothing: from its first start, Sourdine opens at
    /// login. Only once, so the switch in the panel stays yours.
    private func openAtLoginTheFirstTime() {
        guard Bundle.main.bundleURL.pathExtension == "app", !UserDefaults.standard.bool(forKey: "openedAtLoginOnce") else { return }
        UserDefaults.standard.set(true, forKey: "openedAtLoginOnce")
        if !launchAtLogin { setLaunchAtLogin(true) }
    }

    func show(_ snapshot: Guard.Snapshot, live: Bool = false) {
        state = snapshot
        if case .app(let row) = page, let now = snapshot.listeners.first(where: { $0.handle == row.handle }) { page = .app(now) }
        guard live else { return }
        let waiting = Set(snapshot.asks.map(\.handle))
        if !waiting.subtracting(announced).isEmpty {
            if alertSound { Chime.play() }
            alerts.show()
        }
        if waiting.isEmpty { alerts.hide() }
        announced = waiting
        if snapshot.driver == .waitingForPermission { askForTheMicrophone() }
    }

    // MARK: Choices

    /// For the tests: what a click really asked for.
    @ObservationIgnored var onDecide: ((Guard.Row, Choice, Bool) -> Void)?

    func decide(_ row: Guard.Row, _ choice: Choice, onlyThisTime: Bool = false) {
        onDecide?(row, choice, onlyThisTime)
        watcher.decide(row.handle, choice, remember: !onlyThisTime)
    }

    func set(_ rule: Rule, _ choice: Choice) { watcher.setRule(rule.identity, choice) }
    func forget(_ rule: Rule) { watcher.forget(rule.identity.key) }
    func dismiss(_ row: Guard.Row) { watcher.dismiss(row.handle) }
    func setGuarding(_ on: Bool) { watcher.setGuarding(on) }
    func setSource(_ uid: String) { watcher.setSource(uid) }
    func clearHistory() { watcher.clearHistory() }
    func acceptChangedChoices() { watcher.acceptChangedChoices() }

    func quit(_ row: Guard.Row) {
        if row.identity.isApp, let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == row.identity.path }) {
            app.terminate()
        } else {
            kill(row.pid, SIGTERM)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            notice = "Could not change the login item. \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: The Sourdine microphone

    /// Sourdine needs the microphone itself to pass your voice on to the apps you allow.
    @ObservationIgnored private var asking = false
    private func askForTheMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            guard !asking else { return }
            asking = true
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    Model.shared.asking = false
                    Model.shared.microphoneRefused = !granted
                    if granted { Model.shared.watcher.driverChanged() }
                }
            }
        case .denied, .restricted: microphoneRefused = true
        default:
            microphoneRefused = false
            watcher.driverChanged()
        }
    }

    private(set) var microphoneRefused = false

    func checkMicrophoneAgain() { watcher.driverChanged() }

    func openMicrophoneSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    func installMicrophone() {
        guard !installing else { return }
        installing = true
        notice = nil
        Task {
            let result = await DriverInstaller.install()
            installing = false
            switch result {
            case .done:
                if !launchAtLogin { setLaunchAtLogin(true) }
                // Core Audio needs a moment to start again and find the new microphone.
                for wait in [1.5, 2, 3] {
                    try? await Task.sleep(for: .seconds(wait))
                    watcher.driverChanged()
                }
            case .cancelled: break
            case .failed(let text): notice = text
            }
        }
    }

    func removeMicrophone() {
        guard !installing else { return }
        installing = true
        notice = nil
        Task {
            watcher.setGuarding(false)
            let result = await DriverInstaller.remove()
            installing = false
            if case .failed(let text) = result { notice = text }
            try? await Task.sleep(for: .seconds(2))
            watcher.driverChanged()
            watcher.setGuarding(true)
        }
    }
}

/// Two soft notes, made for Sourdine (scripts/chime.py).
enum Chime {
    @MainActor private static let sound = Bundle.main.url(forResource: "alert", withExtension: "wav").flatMap { NSSound(contentsOf: $0, byReference: false) }

    @MainActor static func play() {
        sound?.stop()
        sound?.play()
    }
}
