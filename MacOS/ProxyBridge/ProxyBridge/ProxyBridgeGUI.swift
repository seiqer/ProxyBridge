import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement

// launch-at-login. the desired state lives in the "runAtStartup" working key so
// it can be part of a profile, and applyToSystem keeps the real login item in sync
enum LoginItem {
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "runAtStartup") }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "runAtStartup")
        applyToSystem(enabled)
    }

    static func applyToSystem(_ enabled: Bool) {
        do {
            if enabled, SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            } else if !enabled, SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // registration can fail if the app isn't in /Applications, ignore
        }
    }
}

// no @main here, main.swift starts this for a normal launch (and the command line mode otherwise)
struct ProxyBridgeGUIApp: App {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system
    @StateObject private var viewModel = ProxyBridgeViewModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    // when on, closing the window hides the app to the menu bar instead of quitting
    @AppStorage("closeToMenuBar") private var closeToMenuBar = false

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .environment(\.locale, language.locale)
                .background(WindowAccessor())
                .onChange(of: language) { _, newLanguage in
                    appDelegate.updateLanguage(newLanguage)
                }
                .onAppear {
                    AppDelegate.viewModel = viewModel
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) { }
            
            CommandMenu(language.text("Proxy")) {
                Button(language.text("Proxy Settings...")) {
                    openProxySettingsWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
                
                Button(language.text("Proxy Rules...")) {
                    openProxyRulesWindow()
                }
                .keyboardShortcut("r", modifiers: .command)
                
                Divider()
                
                Toggle(language.text("Enable Traffic Logging"), isOn: Binding(
                    get: { viewModel.isTrafficLoggingEnabled },
                    set: { _ in viewModel.toggleTrafficLogging() }
                ))

                // both saved in the profile (#315)
                Button(language.text("Log Filters...")) {
                    NSApp.sendAction(#selector(AppDelegate.openLogFilters), to: nil, from: nil)
                }
                Toggle(language.text("Auto Clear Logs (keep the last 500)"), isOn: Binding(
                    get: { viewModel.isLogAutoClear },
                    set: { _ in viewModel.toggleLogAutoClear() }
                ))

                // saved in the profile. off: ProxyBridge does not use the system DNS proxy, so another
                // tool can use it, and host name rules and send hostname stop working
                Toggle(language.text("Enable DNS"), isOn: Binding(
                    get: { viewModel.isDNSEnabled },
                    set: { _ in viewModel.toggleDNS() }
                ))
            }

            CommandMenu(language.text("Profile")) {
                ForEach(viewModel.profiles, id: \.self) { name in
                    Button(action: { viewModel.switchProfile(to: name) }) {
                        // checkmark marks the active profile
                        if name == viewModel.activeProfile {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }

                Divider()

                Button(language.text("New Profile...")) {
                    promptProfileName(title: language.text("New Profile"), message: language.text("Enter a name for the new profile.")) {
                        viewModel.createProfile($0)
                    }
                }

                Button(language.format("Rename \"%@\"...", viewModel.activeProfile)) {
                    promptProfileName(title: language.text("Rename Profile"), message: language.text("Enter a new name."), defaultText: viewModel.activeProfile) {
                        viewModel.renameProfile(viewModel.activeProfile, to: $0)
                    }
                }

                Button(language.format("Delete \"%@\"", viewModel.activeProfile)) {
                    viewModel.deleteProfile(viewModel.activeProfile)
                }
                .disabled(viewModel.profiles.count <= 1)

                Divider()

                Button(language.format("Export \"%@\"...", viewModel.activeProfile)) {
                    exportActiveProfile()
                }

                Button(language.text("Import Profile...")) {
                    importProfileFromFile()
                }
            }

            CommandMenu(language.text("Settings")) {
                Menu(language.text("Language")) {
                    LanguagePicker(language: $language)
                        .pickerStyle(.inline)
                        .labelsHidden()
                }
                Divider()
                Toggle(language.text("Close to Menu Bar"), isOn: $closeToMenuBar)
                Toggle(language.text("Run at Startup"), isOn: Binding(
                    get: { LoginItem.isEnabled },
                    set: { LoginItem.setEnabled($0) }
                ))
            }

            CommandGroup(replacing: .help) {
                Button(language.text("Documentation")) {
                    if let url = URL(string: "https://interceptsuite.com/docs/proxybridge/") {
                        NSWorkspace.shared.open(url)
                    }
                }

                Divider()

                Button(language.text("About ProxyBridge")) {
                    openAboutWindow()
                }
            }
        }
        
        Window(language.text("Proxy Settings"), id: "proxy-settings") {
            ProxySettingsView(viewModel: viewModel)
                .environment(\.locale, language.locale)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        
        Window(language.text("Proxy Rules"), id: "proxy-rules") {
            ProxyRulesView(viewModel: viewModel)
                .environment(\.locale, language.locale)
        }
        .defaultPosition(.center)
        
        Window(language.text("About ProxyBridge"), id: "about") {
            AboutView()
                .environment(\.locale, language.locale)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
    
    private func openProxySettingsWindow() {
        NSApp.sendAction(#selector(AppDelegate.openProxySettings), to: nil, from: nil)
    }
    
    private func openProxyRulesWindow() {
        NSApp.sendAction(#selector(AppDelegate.openProxyRules), to: nil, from: nil)
    }
    
    private func openAboutWindow() {
        NSApp.sendAction(#selector(AppDelegate.openAbout), to: nil, from: nil)
    }

    private func exportActiveProfile() {
        let name = viewModel.activeProfile
        guard let data = viewModel.exportProfileData(name) else { return }
        let panel = NSSavePanel()
        panel.title = language.text("Export Profile")
        panel.nameFieldStringValue = "\(name).pbprofile"
        if let type = UTType(filenameExtension: "pbprofile") {
            panel.allowedContentTypes = [type]
        }
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url)
        }
    }

    private func importProfileFromFile() {
        let panel = NSOpenPanel()
        panel.title = language.text("Import Profile")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = [.json]
        if let pb = UTType(filenameExtension: "pbprofile") { types.insert(pb, at: 0) }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            viewModel.importProfile(from: data)
        }
    }

    // small AppKit text prompt, SwiftUI has no clean text-input alert on macOS
    private func promptProfileName(title: String, message: String, defaultText: String = "", onSubmit: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: language.text("OK"))
        alert.addButton(withTitle: language.text("Cancel"))

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = defaultText
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            onSubmit(field.stringValue)
        }
    }
}

struct LanguagePicker: View {
    @Binding var language: AppLanguage

    var body: some View {
        Picker(language.text("Language"), selection: $language) {
            Text(language.text("Follow System")).tag(AppLanguage.system)
            Text(verbatim: "简体中文").tag(AppLanguage.simplifiedChinese)
            Text(verbatim: "English").tag(AppLanguage.english)
        }
    }
}

// The delegate creates separate hosting controllers. Give each its own
// preference observer so changing languages never rebuilds an editor or draft.
private struct LocalizedWindow<Content: View>: View {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system
    let content: Content

    var body: some View {
        content.environment(\.locale, language.locale)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static var viewModel: ProxyBridgeViewModel?
    static weak var shared: AppDelegate?
    static weak var mainWindow: NSWindow?
    // set at launch, tells WindowAccessor to keep the first window hidden
    static var startHidden = false

    private var statusItem: NSStatusItem?
    private var language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: AppLanguage.key) ?? "") ?? .system
    private static let windowPrefix = "ProxyBridge.window."

    private var closeToMenuBar: Bool { UserDefaults.standard.bool(forKey: "closeToMenuBar") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        setupStatusItem()
        // keep the real login item in sync with the active profile's setting
        LoginItem.applyToSystem(LoginItem.isEnabled)

        // a login-item / resume launch is not a "default" launch. if we got here
        // that way and startup is enabled, come up in the menu bar with no window
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if !isDefaultLaunch && LoginItem.isEnabled {
            AppDelegate.startHidden = true
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // never let AppKit decide this. it counts every window, including the one
    // behind the menu bar item, and on macOS 26 dismissing that menu looks like
    // the last window closing, so the app quit when you clicked away from it
    // (#233). the main window's own close decides instead, see windowWillClose.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // close-to-menu-bar off: closing the main window quits, matching the windows
    // "close = exit" behavior. when on, windowShouldClose hides the window instead
    // so this never fires.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === AppDelegate.mainWindow,
              !closeToMenuBar else { return }
        NSApp.terminate(nil)
    }

    // the window's close button, hide to the menu bar instead of closing when enabled
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard closeToMenuBar else { return true }
        sender.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)  // drop the dock icon, live in the menu bar
        return false
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "network", accessibilityDescription: "ProxyBridge")

        statusItem = item
        updateLanguage(language)
    }

    func updateLanguage(_ language: AppLanguage) {
        self.language = language
        for window in NSApp.windows {
            guard let id = window.identifier?.rawValue, id.hasPrefix(Self.windowPrefix) else { continue }
            window.title = language.text(String(id.dropFirst(Self.windowPrefix.count)))
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: language.text("Open ProxyBridge"), action: #selector(showMainWindow), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: language.text("Quit ProxyBridge"), action: #selector(quitApp), keyEquivalent: "q"))
        statusItem?.menu = menu
    }

    @objc private func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        AppDelegate.mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Clear extension memory before app quits
        AppDelegate.viewModel?.stopProxy()

        // Give time for memory clearing to complete
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }

        return .terminateLater
    }
    
    @objc func openProxySettings() {
        openWindow(title: "Proxy Settings", size: NSSize(width: 880, height: 500)) {
            ProxySettingsView(viewModel: AppDelegate.viewModel!)
        }
    }
    
    @objc func openProxyRules() {
        openWindow(title: "Proxy Rules", size: NSSize(width: 1200, height: 600), resizable: true) {
            ProxyRulesView(viewModel: AppDelegate.viewModel!)
        }
    }
    
    @objc func openLogFilters() {
        openWindow(title: "Log Filters", size: NSSize(width: 900, height: 420), resizable: true) {
            LogFiltersView(viewModel: AppDelegate.viewModel!)
        }
    }

    @objc func openAbout() {
        openWindow(title: "About ProxyBridge", size: NSSize(width: 400, height: 350)) {
            AboutView()
        }
    }

    private func openWindow<Content: View>(
        title: String,
        size: NSSize,
        resizable: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        let identifier = NSUserInterfaceItemIdentifier(Self.windowPrefix + title)
        if let window = NSApplication.shared.windows.first(where: { $0.identifier == identifier }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            let controller = NSHostingController(rootView: LocalizedWindow(content: content()))
            let window = NSWindow(contentViewController: controller)
            window.identifier = identifier
            window.title = language.text(title)
            window.setContentSize(size)
            window.styleMask = resizable ? [.titled, .closable, .resizable] : [.titled, .closable]
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }
}

// grabs the main SwiftUI window so the app delegate can intercept its close
struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            AppDelegate.mainWindow = window
            window.delegate = AppDelegate.shared
            // launched at login, keep it hidden in the menu bar
            if AppDelegate.startHidden {
                AppDelegate.startHidden = false
                window.orderOut(nil)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

