import AppKit

/// Where the app keeps settings and keys, which pasteboard it writes to and who translates.
/// Hosted tests get stores of their own, a private pasteboard and a local mock, so they
/// never touch the user's data, the Keychain or the network.
struct AppEnvironment {
    var defaults: UserDefaults
    var pasteboard: NSPasteboard
    var credentials: CredentialStore
    var provider: TranslationProvider

    /// Set when the app works on a pasteboard other than the general one.
    var privatePasteboard: NSPasteboard? {
        pasteboard === NSPasteboard.general ? nil : pasteboard
    }

    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static func current() -> AppEnvironment {
        #if DEBUG
        if isRunningTests { return tests() }
        #endif
        let credentials = KeychainCredentialStore()
        return AppEnvironment(
            defaults: userDefaults, pasteboard: .general, credentials: credentials,
            provider: ChatCompletionsProvider(credentials: credentials)
        )
    }

    /// Debug and Release have the same bundle ID and would share the standard defaults, but
    /// not the keys. Deleting a service in one would leave its key behind in the other.
    static var userDefaults: UserDefaults {
        #if DEBUG
        UserDefaults(suiteName: "io.github.hyperlambdax.duoloom.debug")!
        #else
        .standard
        #endif
    }

    #if DEBUG
    private static func tests() -> AppEnvironment {
        let suiteName = "io.github.hyperlambdax.duoloom.tests"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        SampleServices.install(in: Preferences(defaults: defaults))
        return AppEnvironment(
            defaults: defaults, pasteboard: NSPasteboard(name: NSPasteboard.Name(suiteName)),
            credentials: MemoryCredentialStore(),
            provider: MockTranslationProvider(firstChunkDelay: .milliseconds(80), chunkInterval: .milliseconds(10))
        )
    }
    #endif
}

/// Composition root: creates the shared services and the three window controllers and
/// routes the menu bar entries and global shortcuts to them.
final class AppCoordinator {
    let preferences: Preferences
    let pasteboard: SystemPasteboard
    let hotKeys: HotKeyCenter
    let services: ServiceStore
    let connectionTester: ConnectionTester
    let activation = AppActivation()
    private let fullScreenMenus = FullScreenMenus()
    private let fullScreenTooltips = FullScreenTooltips()
    let composeModel: ComposeModel
    let readingModel: ReadingModel
    private let privatePasteboard: NSPasteboard?

    private(set) lazy var composeController = ComposePanelController(
        model: composeModel, services: services, preferences: preferences, activation: activation,
        privatePasteboard: privatePasteboard,
        openReading: { [unowned self] in self.showReading() },
        openSettings: { [unowned self] tab in self.showSettings(tab) }
    )
    private(set) lazy var readingController = ReadingWindowController(
        model: readingModel, services: services, preferences: preferences, activation: activation,
        privatePasteboard: privatePasteboard,
        openCompose: { [unowned self] in self.showCompose() },
        openSettings: { [unowned self] tab in self.showSettings(tab) }
    )
    private(set) lazy var settingsController = SettingsWindowController(coordinator: self)

    init(environment: AppEnvironment = .current(), registrar: HotKeyRegistering = CarbonHotKeyRegistrar()) {
        let scheduler = TaskDelayScheduler()
        let provider = environment.provider
        let verifier = TechnicalVerifier()
        preferences = Preferences(defaults: environment.defaults)
        services = ServiceStore(preferences: preferences, credentials: environment.credentials)
        pasteboard = SystemPasteboard(environment.pasteboard)
        privatePasteboard = environment.privatePasteboard
        hotKeys = HotKeyCenter(preferences: preferences, registrar: registrar, scheduler: scheduler)
        composeModel = ComposeModel(
            preferences: preferences, pasteboard: pasteboard, services: services,
            provider: provider, verifier: verifier, scheduler: scheduler
        )
        readingModel = ReadingModel(
            pasteboard: pasteboard, services: services, provider: provider, verifier: verifier, scheduler: scheduler
        )
        connectionTester = ConnectionTester(services: services, provider: provider, scheduler: scheduler)
    }

    /// The windows that make DuoLoom the active app have to exist before it gets its Dock icon.
    func createWindows() {
        _ = (readingController, settingsController)
    }

    /// Registers the shortcuts and prepares the compose panel so the first summon is instant.
    func start() {
        services.onProfilesChange = { [weak self] in self?.connectionTester.servicesDidChange() }
        services.onChange = { [weak self] mode in
            switch mode {
            case .compose: self?.composeModel.modelDidChange()
            case .reading: self?.readingModel.modelDidChange()
            }
        }
        // Copies in the reader and settings invalidate a visible compose receipt even before
        // the panel regains the keyboard (SPEC §4.2).
        let recheck: () -> Void = { [weak self] in self?.composeModel.recheckClipboard() }
        readingModel.onClipboardWrite = recheck
        pasteboard.onMenuWrite = recheck
        hotKeys.onTrigger = { [weak self] action in
            switch action {
            case .compose: self?.showCompose()
            case .reading: self?.showReading()
            }
        }
        hotKeys.start()
        _ = composeController
    }

    /// Opened by the user, DuoLoom shows a window, as a click on the Dock icon does. Without a
    /// service neither window can translate, so the settings open there instead. Started at login it
    /// stays in the background, without the foreground it may get from the launch.
    func didLaunch(atLogin: Bool) {
        if atLogin {
            activation.yieldForeground()
        } else if services.profiles.isEmpty {
            showSettings(.services)
        } else {
            showReading()
        }
    }

    /// The Dock icon: the open window used last comes forward. If none is open, the reading
    /// window opens. The compose panel would not know which app to return to, because the
    /// click has already made DuoLoom the app in front (SPEC §7).
    func reopen() {
        let windows: [(window: NSWindow, isOpen: Bool, show: () -> Void)] = [
            (readingController.window, readingController.isOpen, { self.readingController.show(keepingSelection: true) }),
            (composeController.panel, composeModel.round.isOpen, { self.showCompose(keepingSelection: true) }),
            (settingsController.window, settingsController.isOpen, { self.showSettings() }),
        ]
        for window in activation.recentWindows {
            if let target = windows.first(where: { $0.window === window }) {
                // The compose panel is ordered out on dismissal, never closed.
                guard target.isOpen else { continue }
                target.show()
            } else {
                // AppKit owns the standard About window. It has no DuoLoom controller.
                guard window.isVisible || window.isMiniaturized || NSApp.isHidden else { continue }
                activation.bringForward(window)
            }
            return
        }
        (windows.first(where: \.isOpen) ?? windows[0]).show()
    }

    func showCompose(keepingSelection: Bool = false) {
        activation.showPanelWhenReady { [weak self] in
            self?.composeController.show(keepingSelection: keepingSelection)
        }
    }

    func showReading() {
        readingController.show()
    }

    /// Opens the settings on `tab`, or on the one shown last.
    func showSettings(_ tab: SettingsTab? = nil) {
        settingsController.show(tab)
    }

    /// Settings › Clear Both Windows: drops both windows' text, results and undo history.
    /// The system clipboard is left alone. Both sessions are invalidated before anything is
    /// removed, so nothing that is still under way can put text back (SPEC §6).
    func clearAllWindows() {
        composeModel.session.reset()
        readingModel.session.reset()
        composeController.clearContent()
        readingController.clearContent()
    }
}
