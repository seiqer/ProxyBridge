import SwiftUI
import NetworkExtension
import UniformTypeIdentifiers
import AppKit

private extension DefaultProxy {
    static func unavailableLabel(includeChildren: Bool) -> String {
        includeChildren ? "Default (no proxy, BLOCK)" : "Default (no proxy, goes DIRECT)"
    }
}

struct ProxyRulesView: View {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system
    @ObservedObject var viewModel: ProxyBridgeViewModel
    @State private var rules: [ProxyRule] = []
    @State private var selectedRuleIds: Set<String> = []
    @State private var showAddRule = false
    @State private var editingRule: ProxyRule?
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Proxy Rules")
                    .font(.title2)
                    .fontWeight(.semibold)
                
                Spacer()
                
                Button(action: { 
                    if selectedRuleIds.count == rules.count {
                        selectedRuleIds.removeAll()
                    } else {
                        selectedRuleIds = Set(rules.map { $0.id })
                    }
                }) {
                    HStack {
                        Image(systemName: selectedRuleIds.count == rules.count ? "checkmark.square" : "square")
                        Text(LocalizedStringKey(selectedRuleIds.count == rules.count ? "Deselect All" : "Select All"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .disabled(rules.isEmpty)
                
                Button(action: { exportSelectedRules() }) {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                        Text("Export")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .disabled(selectedRuleIds.isEmpty)
                
                Button(action: { importRulesFromFile() }) {
                    HStack {
                        Image(systemName: "square.and.arrow.down")
                        Text("Import")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                
                Button(action: { showAddRule = true }) {
                    HStack {
                        Image(systemName: "plus")
                        Text("Add Rule")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            
            if let error = viewModel.ruleSyncError {
                Label(LocalizedStringKey(error), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }
            if rules.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("No rules configured")
                        .font(.title3)
                        .foregroundColor(.gray)
                    Text("Click 'Add Rule' to create your first rule")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
            } else {
                Table(rules) {
                    TableColumn("") { rule in
                        Toggle("", isOn: Binding(
                            get: { selectedRuleIds.contains(rule.id) },
                            set: { isSelected in
                                if isSelected {
                                    selectedRuleIds.insert(rule.id)
                                } else {
                                    selectedRuleIds.remove(rule.id)
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                    }
                    .width(32)

                    TableColumn("On") { rule in
                        Toggle("", isOn: binding(for: rule))
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    .width(44)

                    TableColumn("") { rule in
                        HStack(spacing: 12) {
                            Button(action: { editingRule = rule }) {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.blue)
                            .help("Edit")

                            Button(action: { deleteRule(rule) }) {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.red)
                            .help("Delete")

                            // rules apply top to bottom, so the order matters
                            let index = rules.firstIndex(where: { $0.id == rule.id }) ?? 0
                            Button(action: { moveRule(at: index, by: -1) }) {
                                Image(systemName: "arrow.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                            .help("Move Up")

                            Button(action: { moveRule(at: index, by: 1) }) {
                                Image(systemName: "arrow.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == rules.count - 1)
                            .help("Move Down")
                        }
                    }
                    .width(110)

                    TableColumn("SR") { rule in
                        let index = (rules.firstIndex(where: { $0.id == rule.id }) ?? 0) + 1
                        Text(verbatim: "\(index)")
                    }
                    .width(32)

                    TableColumn("Name") { rule in
                        Text(rule.name.isEmpty ? "=" : rule.name)
                            .foregroundColor(rule.name.isEmpty ? .secondary : .primary)
                    }
                    .width(min: 90, ideal: 120)

                    TableColumn("Process / Bundle ID") { rule in
                        HStack(spacing: 4) {
                            if rule.includeChildren {
                                Image(systemName: "arrow.triangle.branch")
                                    .help("Includes child processes")
                                    .accessibilityLabel("Includes child processes")
                            }
                            Text(rule.processNames.isEmpty ? language.text("Any") : rule.processNames)
                        }
                    }
                    .width(min: 100, ideal: 140)

                    TableColumn("Target Hosts") { rule in
                        Text((rule.targetHosts.isEmpty ? language.text("Any") : rule.targetHosts) + (rule.includeLocalhost ? " + localhost" : ""))
                    }
                    .width(min: 100, ideal: 150)

                    TableColumn("Target Ports") { rule in
                        Text(rule.targetPorts.isEmpty ? language.text("Any") : rule.targetPorts)
                    }
                    .width(min: 70, ideal: 100)

                    TableColumn("Protocol") { rule in
                        Text(rule.ruleProtocol == "BOTH" ? language.text("BOTH") : rule.ruleProtocol)
                    }
                    .width(64)

                    TableColumn("Action") { rule in
                        Text(actionDisplayName(rule))
                            .foregroundColor(actionColor(rule))
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .width(min: 120, ideal: 160)
                }
                .padding()
            }
        }
        .frame(minWidth: 900, minHeight: 500)
        .onAppear {
            loadRules()
        }
        // reload when the active profile changes so an open window isn't stale
        .onChange(of: viewModel.activeProfile) { _ in
            selectedRuleIds.removeAll()
            loadRules()
        }
        .sheet(isPresented: $showAddRule) {
            RuleEditorView(viewModel: viewModel, onCommit: { commitRule($0) })
        }
        .sheet(item: $editingRule) { rule in
            RuleEditorView(viewModel: viewModel, existingRule: rule, onCommit: { commitRule($0) })
        }
    }
    
    private func binding(for rule: ProxyRule) -> Binding<Bool> {
        Binding(
            get: { rule.enabled },
            set: { newValue in
                toggleRule(rule, enabled: newValue)
            }
        )
    }
    
    private func actionColor(_ rule: ProxyRule) -> Color {
        switch rule.action {
        case "BLOCK": return .red
        case "DIRECT": return .blue
        case DefaultProxy.action: return viewModel.effectiveDefaultProxy == nil ? (rule.includeChildren ? .red : .blue) : .green
        default: return viewModel.proxyConfigs.contains { $0.id == rule.action } ? .green : .red
        }
    }

    private func actionDisplayName(_ rule: ProxyRule) -> String {
        switch rule.action {
        case "DIRECT", "BLOCK": return language.text(rule.action)
        case DefaultProxy.action:
            if let proxy = viewModel.effectiveDefaultProxy { return language.format("Default (%@)", proxy.displayName(in: language)) }
            return language.text(DefaultProxy.unavailableLabel(includeChildren: rule.includeChildren))
        default:
            return viewModel.proxyConfigs.first(where: { $0.id == rule.action })?.displayName(in: language) ?? language.text("BLOCK (missing proxy)")
        }
    }
    
    // rules live in UserDefaults on the gui side, the extension is just a mirror
    private func loadRules() {
        let dicts = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        rules = dicts.map { ProxyRule(dict: $0) }
    }

    // persist the current list and push it to the extension if the tunnel is up
    private func saveAndSync() {
        UserDefaults.standard.set(rules.map { $0.toDict() }, forKey: "proxyRules")
        if let session = viewModel.tunnelSession {
            viewModel.syncRules(session: session)
        }
    }

    func commitRule(_ rule: ProxyRule) {
        if let index = rules.firstIndex(where: { $0.localId == rule.localId }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        saveAndSync()
    }

    private func deleteRule(_ rule: ProxyRule) {
        rules.removeAll { $0.localId == rule.localId }
        selectedRuleIds.remove(rule.localId)
        saveAndSync()
    }

    private func moveRule(at index: Int, by offset: Int) {
        guard rules.indices.contains(index), rules.indices.contains(index + offset) else { return }
        rules.swapAt(index, index + offset)
        saveAndSync()
    }

    private func toggleRule(_ rule: ProxyRule, enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.localId == rule.localId }) else { return }
        rules[index].enabled = enabled
        saveAndSync()
    }
    
    private func getSelectedRules() -> [ProxyRule] {
        return rules.filter { selectedRuleIds.contains($0.id) }
    }
    
    private func exportSelectedRules() {
        guard !selectedRuleIds.isEmpty else { return }
        
        let selectedRules = getSelectedRules()
        
        let savePanel = NSSavePanel()
        savePanel.title = language.text("Export Proxy Rules")
        savePanel.message = language.text("Choose a location to save the selected rules")
        savePanel.nameFieldStringValue = "ProxyBridge-Rules.json"
        savePanel.allowedContentTypes = [.json]
        savePanel.canCreateDirectories = true
        
        let response = savePanel.runModal()
        guard response == .OK, let url = savePanel.url else { return }
        
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(selectedRules)
            try data.write(to: url)
        } catch {
            print("Export failed: \(error)")
        }
    }
    
    private func importRulesFromFile() {
        let openPanel = NSOpenPanel()
        openPanel.title = language.text("Import Proxy Rules")
        openPanel.message = language.text("Choose a rules file to import")
        openPanel.allowedContentTypes = [.json]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        
        let response = openPanel.runModal()
        guard response == .OK, let url = openPanel.urls.first else { return }
        
        importRules(from: url)
    }
    
    private func importRules(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let importedRules = try JSONDecoder().decode([ProxyRule].self, from: data)
            // decode drops localId so each imported rule already has a fresh one
            rules.append(contentsOf: importedRules)
            saveAndSync()
        } catch {
            print("Failed to import rules: \(error)")
        }
    }
}

struct RuleEditorView: View {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system
    @ObservedObject var viewModel: ProxyBridgeViewModel
    var existingRule: ProxyRule?
    var onCommit: (ProxyRule) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var ruleName: String
    @State private var processNames: String
    @State private var targetHosts: String
    @State private var targetPorts: String
    @State private var selectedProtocol: String
    @State private var selectedAction: String
    @State private var includeLocalhost: Bool
    @State private var includeChildren: Bool
    @State private var uncoveredApps = ""

    private var isEditMode: Bool { existingRule != nil }

    init(viewModel: ProxyBridgeViewModel, existingRule: ProxyRule? = nil, onCommit: @escaping (ProxyRule) -> Void) {
        self.viewModel = viewModel
        self.existingRule = existingRule
        self.onCommit = onCommit

        _ruleName = State(initialValue: existingRule?.name ?? "")
        _processNames = State(initialValue: existingRule?.processNames ?? "*")
        _targetHosts = State(initialValue: existingRule?.targetHosts ?? "*")
        _targetPorts = State(initialValue: existingRule?.targetPorts ?? "*")
        _selectedProtocol = State(initialValue: existingRule?.ruleProtocol ?? "TCP")
        // a new rule follows the default proxy when there is a proxy, otherwise it is direct
        let defaultAction = existingRule?.action ?? (viewModel.proxyConfigs.isEmpty ? "DIRECT" : DefaultProxy.action)
        _selectedAction = State(initialValue: defaultAction)
        _includeLocalhost = State(initialValue: existingRule?.includeLocalhost ?? false)
        _includeChildren = State(initialValue: existingRule?.includeChildren ?? false)
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(LocalizedStringKey(isEditMode ? "Edit Rule" : "Add Rule"))
                .font(.title2)
                .fontWeight(.semibold)

            Form {
                Section {
                    formField(
                        label: "Rule Name",
                        placeholder: "Optional, e.g. Work traffic",
                        text: $ruleName,
                        hint: "Shown in the rules list. Leave empty if you don't need one."
                    )

                    formField(
                        label: "Process / Bundle Identifier",
                        placeholder: "*",
                        text: $processNames,
                        hint: "Match a process name, executable path or bundle ID. Separate patterns with a comma or semicolon.",
                        trailingButton: ("Choose App...", chooseApps)
                    )
                    if !uncoveredApps.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                            Text(language.format(
                                "Only the bundle id was added for %@, so its helper programs are not covered. The path has a character a rule cannot hold (; , or *), or it is not an app.",
                                uncoveredApps
                            )).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Include Children", isOn: $includeChildren)
                            .toggleStyle(.checkbox)
                            .fontWeight(.medium)
                        Text("Also match descendants while their parent chain can be verified. For a command in Terminal, enter the command's executable name or path.")
                            .font(.caption).foregroundColor(.secondary)
                    }

                    formField(
                        label: "Target hosts",
                        placeholder: "*",
                        text: $targetHosts,
                        hint: "IP: 127.0.0.1; 192.168.1.*; 10.0.0.1-10.0.0.254; ::1   Domain: github.com; *.github.com; *google*"
                    )
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.isDNSEnabled ? "info.circle" : "exclamationmark.triangle.fill")
                            .foregroundColor(viewModel.isDNSEnabled ? .secondary : .orange)
                        Text(language.text(viewModel.isDNSEnabled
                             ? "Host names only match when Enable DNS is on in the Proxy menu. IP addresses always work."
                             : "Enable DNS is off in the Proxy menu, so host names do not match. IP addresses still work."))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    
                    formField(
                        label: "Target ports",
                        placeholder: "*",
                        text: $targetPorts,
                        hint: "Example: 80; 8000-9000; 3128"
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Include localhost traffic (127.0.0.1, ::1)", isOn: $includeLocalhost)
                            .fontWeight(.medium)
                        Text("Off: connections to this Mac itself are never touched by this rule. On: they can match it too, so a browser can be sent to a local server through the proxy. TCP only. Do not use it with * on a proxy that runs on this Mac, that proxy's own traffic would loop.")
                            .font(.caption).foregroundColor(.secondary)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: "info.circle").foregroundColor(.secondary)
                        Text("UDP uses the first destination for the entire socket. If it is unknown, rules with Include Children require unrestricted hosts and ports.")
                            .font(.caption).foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Protocol")
                            .fontWeight(.medium)
                        Picker("", selection: $selectedProtocol) {
                            Text("TCP").tag("TCP")
                            Text("UDP").tag("UDP")
                            Text("BOTH").tag("BOTH")
                        }
                        .pickerStyle(.segmented)
                        if selectedProtocol == "UDP" || selectedProtocol == "BOTH" {
                            HStack(alignment: .top, spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                Text("UDP only works with a SOCKS5 proxy. Not all SOCKS5 proxies support UDP by default, and SOCKS5 UDP support does not guarantee QUIC or HTTP/3 works - verify your proxy supports these separately.")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Action")
                            .fontWeight(.medium)
                        Picker("", selection: $selectedAction) {
                            Text("DIRECT").tag("DIRECT")
                            Text("BLOCK").tag("BLOCK")
                            if !viewModel.proxyConfigs.isEmpty {
                                Divider()
                                Text(language.format("Default (%@)", viewModel.effectiveDefaultProxy?.displayName(in: language) ?? language.text("no proxy"))).tag(DefaultProxy.action)
                                Divider()
                                ForEach(viewModel.proxyConfigs) { config in
                                    Text(config.displayName(in: language)).tag(config.id)
                                }
                            } else if selectedAction == DefaultProxy.action {
                                Text(language.text(DefaultProxy.unavailableLabel(includeChildren: includeChildren))).tag(DefaultProxy.action)
                            }
                            if !DefaultProxy.reservedActions.contains(selectedAction),
                               !viewModel.proxyConfigs.contains(where: { $0.id == selectedAction }) {
                                Text("BLOCK (missing proxy)").tag(selectedAction)
                            }
                        }
                        .pickerStyle(.menu)
                        if selectedProtocol == "UDP" || selectedProtocol == "BOTH" {
                            let chosenId = selectedAction == DefaultProxy.action ? viewModel.effectiveDefaultProxy?.id : selectedAction
                            let noUDP = viewModel.proxyConfigs.first(where: { $0.id == chosenId }).map { $0.type.lowercased() != "socks5" } ?? false
                            if noUDP {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                    Text("HTTP proxies and chains cannot carry UDP. Matching UDP traffic will be blocked.")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                        if viewModel.proxyConfigs.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "info.circle").foregroundColor(.secondary)
                                Text("No proxy servers configured - add one in Proxy Settings.")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Save Rule") {
                    saveRule()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal)
        }
        .padding()
        .frame(width: 600, height: 700)
    }
    
    @ViewBuilder
    private func formField(label: LocalizedStringKey, placeholder: LocalizedStringKey, text: Binding<String>, hint: String,
                           trailingButton: (title: LocalizedStringKey, action: () -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .fontWeight(.medium)
            HStack {
                TextField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .accessibilityLabel(Text(label))
                if let button = trailingButton {
                    Button(button.title, action: button.action)
                }
            }
            // Markdown would swallow the asterisks in wildcard examples.
            Text(verbatim: language.text(hint))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
    
    // the sandbox only lets the app read what the user picks here. a picked app adds its bundle id and the
    // path of the bundle, so the helpers and programs inside it match too
    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.title = language.text("Choose Apps")
        panel.message = language.text("Pick the apps this rule is for. Their helper programs are included.")
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }

        var notCovered: [String] = []
        for appURL in panel.urls {
            let patterns = AppRulePattern.patterns(for: appURL)
            if !AppRulePattern.coversHelpers(patterns) { notCovered.append(AppRulePattern.displayName(of: appURL)) }
            processNames = AppRulePattern.merge(patterns, into: processNames)
        }
        if panel.urls.count == 1, ruleName.trimmingCharacters(in: .whitespaces).isEmpty {
            ruleName = AppRulePattern.displayName(of: panel.urls[0])
        }
        uncoveredApps = notCovered.joined(separator: ", ")
    }

    private func saveRule() {
        let rule = ProxyRule(
            localId: existingRule?.localId ?? UUID().uuidString,
            name: ruleName.trimmingCharacters(in: .whitespaces),
            processNames: processNames,
            targetHosts: targetHosts,
            targetPorts: targetPorts,
            ruleProtocol: selectedProtocol,
            action: selectedAction,
            enabled: existingRule?.enabled ?? true,
            includeLocalhost: includeLocalhost,
            includeChildren: includeChildren
        )
        onCommit(rule)
        dismiss()
    }
}

struct RulesDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    
    var rules: [ProxyRule]
    
    init(rules: [ProxyRule]) {
        self.rules = rules
    }
    
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        rules = try decoder.decode([ProxyRule].self, from: data)
    }
    
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(rules)
        return FileWrapper(regularFileWithContents: data)
    }
}
