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

    enum Page: Equatable { case main, history, app(Guard.Row), sight(Sighting) }

    var page = Page.main
    private(set) var state = Guard.Snapshot()
    /// The camera and the screen.
    private(set) var sight = Lookout.Snapshot()
    /// The last time something stopped Sourdine, until you have seen it.
    private(set) var stop: Keeper.Stop?
    private(set) var stopCount = 0
    var notice: String?
    var launchAtLogin = KeeperLink.isOn
    var keeperNeedsApproval = KeeperLink.needsApproval
    var alertSound = UserDefaults.standard.object(forKey: "alertSound") as? Bool ?? true {
        didSet { UserDefaults.standard.set(alertSound, forKey: "alertSound") }
    }
    private(set) var installing = false

    @ObservationIgnored private let watcher = Guard()
    @ObservationIgnored private let lookout = Lookout()
    @ObservationIgnored private lazy var alerts = AlertWindow(model: self)
    @ObservationIgnored private var announced: Set<String> = []

    /// Real use. Previews and screenshots only call `show`.
    func start() {
        if Bundle.main.bundleURL.pathExtension == "app" {
            stop = KeeperLink.begin()
            stopCount = KeeperLink.stops.count
            KeeperLink.takeOverTheLoginItem()
            openAtLoginTheFirstTime()
            launchAtLogin = KeeperLink.isOn
            keeperNeedsApproval = KeeperLink.needsApproval
        }
        watcher.onChange = { [weak self] in self?.show($0, live: true) }
        watcher.start()
        lookout.onChange = { [weak self] in self?.show($0, live: true) }
        lookout.start()
        Updater.shared.start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Model.shared.watcher.stop()
                Model.shared.lookout.stop()
                KeeperLink.end()
            }
        }
        if stop != nil { announce() }
    }

    /// A guard that doesn't start with the Mac guards nothing: from its first start, Sourdine opens at
    /// login, through its keeper. Only once, so the switch in the panel stays yours.
    private func openAtLoginTheFirstTime() {
        guard !UserDefaults.standard.bool(forKey: "openedAtLoginOnce") else { return }
        UserDefaults.standard.set(true, forKey: "openedAtLoginOnce")
        if !KeeperLink.isOn { setLaunchAtLogin(true) }
    }

    func show(_ snapshot: Guard.Snapshot, live: Bool = false) {
        state = snapshot
        if case .app(let row) = page, let now = snapshot.listeners.first(where: { $0.handle == row.handle }) { page = .app(now) }
        guard live else { return }
        announce()
        if snapshot.driver == .waitingForPermission { askForTheMicrophone() }
    }

    func show(_ snapshot: Lookout.Snapshot, live: Bool = false) {
        sight = snapshot
        guard live else { return }
        announce()
    }

    /// A new alert rings once; the window goes away when nothing is left to decide.
    private func announce() {
        let waiting = Set(state.asks.map { "mic/\($0.handle)" } + sight.asks.map(\.id) + (stop.map { ["stop/\($0.id)"] } ?? []))
        if !waiting.subtracting(announced).isEmpty {
            if alertSound { Chime.play() }
            alerts.show()
        }
        if waiting.isEmpty { alerts.hide() }
        announced = waiting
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
    func clearHistory() {
        watcher.clearHistory()
        lookout.clearHistory()
    }

    func acceptChangedChoices() {
        watcher.acceptChangedChoices()
        lookout.acceptChangedChoices()
    }

    // MARK: Camera and screen

    func decide(_ sighting: Sighting, _ verdict: Verdict, onlyThisTime: Bool = false) {
        lookout.decide(sighting, verdict, remember: !onlyThisTime)
    }

    func dismiss(_ sighting: Sighting) { lookout.dismiss(sighting) }
    func set(_ rule: WatchRule, _ verdict: Verdict) { lookout.set(rule, verdict) }
    func forget(_ rule: WatchRule) { lookout.forget(rule) }

    func openPrivacySettings(_ sensor: Sensor) {
        let pane = sensor == .camera ? "Privacy_Camera" : sensor == .screen ? "Privacy_ScreenCapture" : "Privacy_Microphone"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: When something stops Sourdine

    func dismissStop() {
        stop = nil
        stopCount = 0
        KeeperLink.forgetStops()
        announce()
    }

    func quitFromMenu() { KeeperLink.quitFromMenu() }

    func approveKeeper() { SMAppService.openSystemSettingsLoginItems() }

    func quit(_ row: Guard.Row) {
        if row.identity.isApp, let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == row.identity.path }) {
            app.terminate()
        } else {
            kill(row.pid, SIGTERM)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try KeeperLink.setOn(on)
        } catch {
            notice = "Could not change the login item. \(error.localizedDescription)"
        }
        launchAtLogin = KeeperLink.isOn
        keeperNeedsApproval = KeeperLink.needsApproval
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
