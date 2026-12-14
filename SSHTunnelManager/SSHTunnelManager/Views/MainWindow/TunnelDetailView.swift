import SwiftUI

@MainActor
struct TunnelDetailView: View {
    let tunnel: Tunnel
    @Binding var notificationsEnabled: Bool
    @State private var showPreferences = false
    let edit: (Tunnel, UUID?) -> Void
    @Environment(TunnelManager.self) private var tunnelManager
    @State private var activeNetworkService: String?

    private var status: ConnectionStatus { tunnelManager.status(for: tunnel) }
    private var lastError: String? { tunnelManager.lastError(for: tunnel) }
    @State private var showUsage = false
    @State private var showDetails = false
    @State private var helpType: ForwardType?

    private var host: String {
        tunnel.useAlias && tunnel.port == 22 ? tunnel.host : "\(tunnel.host):\(tunnel.port)"
    }

    private func setting(_ key: WritableKeyPath<Tunnel, Bool>) -> Binding<Bool> {
        Binding(get: { tunnel[keyPath: key] }, set: { value in
            var updated = tunnel
            updated[keyPath: key] = value
            tunnelManager.updateTunnel(updated)
        })
    }

    private var connection: some View {
        Section {
            HStack {
                Image(systemName: "server.rack").foregroundStyle(.secondary)
                Text(host).font(.system(.body, design: .monospaced).weight(.medium))
                    .textSelection(.enabled)
                Spacer()
                if status == .disconnected {
                    Button("Connect") { tunnelManager.toggle(tunnel: tunnel) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(lastError == nil ? "Disconnect" : "Stop retrying") {
                        tunnelManager.toggle(tunnel: tunnel)
                    }
                }
            }
            HStack {
                StatusIndicator(status: status, isFailed: lastError != nil)
                Text(lastError == nil ? status.title : "Failed")
                Spacer()
                Button("Details") { showDetails.toggle() }
                    .popover(isPresented: $showDetails) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(tunnel.name).font(.headline)
                            LabeledContent(tunnel.useAlias ? "SSH Alias" : "Host", value: host)
                            LabeledContent("Port Forwarding", value: tunnel.mappingsSummary)
                            if let lastError { Text(lastError).foregroundStyle(.red) }
                            UsageRow(label: "SSH", value: sshCommand(for: tunnel))
                        }
                        .textSelection(.enabled)
                        .padding().frame(width: 335)
                    }
            }
            if let lastError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let mapping = tunnelManager.blockedMapping(for: tunnel) {
                        Button("Change Port") { edit(tunnel, mapping.id) }
                    }
                }
            }
            if let jump = tunnel.proxyJump, !jump.isEmpty, tunnel.customCommand?.isEmpty != false {
                LabeledContent {
                    Text(jump).monospaced().textSelection(.enabled)
                } label: {
                    Label("Jump host", systemImage: "arrow.triangle.branch")
                }
            }
        }
    }

    private var notificationSetting: Binding<Bool> {
        let muted = setting(\.muteNotifications)
        return Binding(get: { !muted.wrappedValue }, set: { muted.wrappedValue = !$0 })
    }

    private var options: some View {
        Section {
            if notificationsEnabled {
                Toggle(isOn: notificationSetting) {
                    Label("Notify on status changes", systemImage: "bell")
                }
            } else {
                LabeledContent {
                    Button("Preferences") { showPreferences = true }
                        .popover(isPresented: $showPreferences) {
                            AppPreferencesView(notificationsEnabled: $notificationsEnabled)
                        }
                } label: {
                    Label("Notifications off", systemImage: "bell.slash")
                }
            }
            Toggle(isOn: setting(\.autoConnect)) {
                Label("Auto-connect on launch", systemImage: "bolt.circle")
            }
        }
        .toggleStyle(.switch)
    }

    private var types: [ForwardType] {
        ForwardType.allCases.filter { type in
            tunnel.expandedReverseProxy.portMappings.contains { $0.forward == type }
        }
    }

    private func mappings(_ type: ForwardType) -> some View {
        let rows = tunnel.expandedReverseProxy.portMappings.filter { $0.forward == type }
        return Section {
            ForwardPath(type: type, host: tunnel.host)
            ViewThatFits(in: .horizontal) {
                mappingTable(rows, type: type).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { mapping in
                        if mapping.id != rows.first?.id { Divider() }
                        HStack {
                            address(mapping.listener)
                            CopyButton(value: mapping.copyAddress)
                        }
                        Label(mapping.destination, systemImage: "arrow.turn.down.right")
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            HStack {
                Text(type.heading).layoutPriority(1)
                Button { helpType = type } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless)
                    .help(type.explanation)
                    .popover(isPresented: Binding(get: { helpType == type }, set: { if !$0 { helpType = nil } })) {
                        Text(type.explanation).padding().frame(width: 270)
                    }
                Spacer()
                if type == types.first {
                    Button {
                        var draft = tunnel
                        draft.appendMapping(avoiding: tunnelManager.tunnels)
                        edit(draft, draft.portMappings.last?.id)
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("Add Port Mapping", systemImage: "plus").fixedSize()
                            Image(systemName: "plus")
                        }
                    }
                    .help("Add Port Mapping")
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    var body: some View {
        Form {
            connection
            options
            ForEach(types, id: \.self) { type in mappings(type) }
            ExtraReverseForwards(tunnel: tunnel.expandedReverseProxy)
            Section {
                DisclosureGroup("SSH Command") {
                    UsageRow(label: "SSH", value: sshCommand(for: tunnel))
                }
            }
            if status == .connected {
                Section {
                    DisclosureGroup("Usage", isExpanded: $showUsage) {
                        ForEach(tunnel.expandedReverseProxy.portMappings) { mapping in
                            switch mapping.forward {
                            case .dynamic:
                                UsageRow(label: "Proxy", value: "\(mapping.localHost):\(mapping.localPort)")
                                UsageRow(label: "socks5h", value: "socks5h://\(mapping.localHost):\(mapping.localPort)")
                                UsageRow(label: "socks5", value: "socks5://\(mapping.localHost):\(mapping.localPort)")
                                // System-level proxy stays a pair of short, glanceable
                                // terminal commands the user can audit before running —
                                // the app itself never touches system settings, so a
                                // crash or dropped tunnel can't strand the system
                                // behind a dead proxy (issue #20). The service name is
                                // detected read-only by the app, see activeNetworkService.
                                let svc = activeNetworkService ?? "Wi-Fi"
                                UsageRow(
                                    label: "Sys on",
                                    value: "networksetup -setsocksfirewallproxy \"\(svc)\" \(mapping.localHost) \(mapping.localPort) && networksetup -setsocksfirewallproxystate \"\(svc)\" on"
                                )
                                UsageRow(
                                    label: "Sys off",
                                    value: "networksetup -setsocksfirewallproxystate \"\(svc)\" off"
                                )
                                Text("Sys on routes all of this Mac's traffic through the proxy (\(svc) is your current network service); Sys off restores it. Run them in a terminal; needs an admin account. Sys off stays shown here while the tunnel is down.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .reverseDynamic:
                                UsageRow(label: String(localized: "On server"), value: mapping.copyAddress)
                            case .remote:
                                UsageRow(
                                    label: "R :\(mapping.remotePort)",
                                    value: String(localized: "Server \(mapping.listener) → this Mac \(mapping.destination)")
                                )
                            case .local:
                                UsageRow(
                                    label: String(localized: "Local"),
                                    value: mapping.localAddress
                                )
                            }
                        }
                    }
                }
            } else if tunnel.portMappings.contains(where: { $0.forward == .dynamic }) {
                // Keep the Sys off line visible while the tunnel is down — it's
                // needed most right after a dead SOCKS tunnel left the system
                // behind an unreachable proxy, which is exactly when the
                // connected-only Usage section above disappears.
                Section {
                    let svc = activeNetworkService ?? "Wi-Fi"
                    UsageRow(
                        label: "Sys off",
                        value: "networksetup -setsocksfirewallproxystate \"\(svc)\" off"
                    )
                    Text("If you enabled the system-level SOCKS proxy while the tunnel was up, this restores direct internet access.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Usage")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 4)
        .onAppear { showUsage = types.contains(where: \.isDynamic) }
        .task(id: tunnel.portMappings) {
            guard tunnel.portMappings.contains(where: { $0.forward == .dynamic }) else { return }
            activeNetworkService = await Task.detached {
                NetworkServiceDetector.activeService()
            }.value
        }
    }

    private func mappingTable(_ rows: [PortMapping], type: ForwardType) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 12) {
            GridRow {
                Text(type.listensRemotely ? "Remote listener" : "Local listener")
                Color.clear.frame(width: 12, height: 1)
                Text(type == .remote ? "Local destination" : "Destination")
                Color.clear.frame(width: 16, height: 1)
            }
            .foregroundStyle(.secondary)
            .font(.caption)
            ForEach(rows) { mapping in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    address(mapping.listener).frame(minWidth: 130)
                    Image(systemName: "arrow.right").foregroundStyle(.orange)
                    address(mapping.destination).frame(minWidth: 130)
                    CopyButton(value: mapping.copyAddress)
                }
            }
        }
    }

    private func address(_ value: String) -> some View {
        Text(value)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sshCommand(for tunnel: Tunnel) -> String {
        // Custom command mode mirrors TunnelManager: only -N, the forwards,
        // extra options, and the host — none of the OpenSSH-specific flags.
        if let custom = tunnel.customCommand?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            var cmd = "\(custom) -N"
            cmd += " " + tunnel.portMappings.flatMap(\.forwardArguments).joined(separator: " ")
            if let extra = tunnel.extraOptions?.trimmingCharacters(in: .whitespaces), !extra.isEmpty {
                cmd += " \(extra)"
            }
            cmd += " \(tunnel.host)"
            return cmd
        }

        var cmd = "ssh -N"
        cmd += " " + tunnel.portMappings.flatMap(\.forwardArguments).joined(separator: " ")
        // Neutralize login-oriented alias directives so this command is safe to
        // copy/paste for a forward (mirrors how the app launches the tunnel).
        cmd += " -o RequestTTY=no -o RemoteCommand=none -o ControlMaster=no"
        if let controlPath = tunnel.controlPath?.trimmingCharacters(in: .whitespaces), !controlPath.isEmpty {
            cmd += " -o ControlPath=\(controlPath)"
        } else {
            cmd += " -o ControlPath=none"
        }
        cmd += " -o ServerAliveInterval=\(tunnel.serverAliveInterval ?? Tunnel.defaultServerAliveInterval)"
        cmd += " -o ServerAliveCountMax=\(tunnel.serverAliveCountMax ?? Tunnel.defaultServerAliveCountMax)"
        cmd += " -o ConnectionAttempts=2 -o BatchMode=yes"
        if let connectTimeout = tunnel.connectTimeout {
            cmd += " -o ConnectTimeout=\(connectTimeout)"
        }
        if tunnel.compression {
            cmd += " -C"
        }
        if tunnel.disableTCPKeepAlive {
            cmd += " -o TCPKeepAlive=no"
        }
        if tunnel.skipHostKeyCheck {
            cmd += " -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
        }
        if let proxyJump = tunnel.proxyJump?.trimmingCharacters(in: .whitespaces), !proxyJump.isEmpty {
            cmd += " -J \(proxyJump)"
        }
        // Host mode passes -p (non-default port only) and -i; alias mode lets
        // ~/.ssh/config supply both. (issue #10)
        if !tunnel.useAlias {
            if tunnel.port != 22 {
                cmd += " -p \(tunnel.port)"
            }
            if let identityFile = tunnel.identityFile, !identityFile.isEmpty {
                cmd += " -i \(identityFile) -o IdentitiesOnly=yes"
            }
        }
        if let extra = tunnel.extraOptions?.trimmingCharacters(in: .whitespaces), !extra.isEmpty {
            cmd += " \(extra)"
        }
        if let localCommand = tunnel.localCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
           !localCommand.isEmpty {
            // Single-quote so the copy-pasted command survives the shell;
            // embedded single quotes become the standard '\'' dance.
            let quoted = localCommand.replacingOccurrences(of: "'", with: "'\\''")
            cmd += " -o PermitLocalCommand=yes -o 'LocalCommand=\(quoted)'"
        }
        cmd += " \(tunnel.host)"
        return cmd
    }

}

private struct ExtraReverseForwards: View {
    let tunnel: Tunnel

    var body: some View {
        if !tunnel.extraReverseForwards.isEmpty {
            Section("Reverse forwards in extra SSH options") {
                Text(tunnel.extraReverseForwards.map { "-R " + $0 }.joined(separator: "\n"))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Text("Already included in the command. Edit under Advanced instead of adding the same listener again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private extension ForwardType {
    var heading: LocalizedStringKey {
        switch self {
        case .local: "Local Port Forwarding"
        case .remote: "Remote Port Forwarding"
        case .dynamic: "Dynamic Port Forwarding"
        case .reverseDynamic: "Reverse SOCKS"
        }
    }

    var explanation: LocalizedStringKey {
        switch self {
        case .local: "Connect to this Mac’s listening port. The SSH server forwards traffic to the destination."
        case .remote: "The server listens on the remote port. This Mac connects to the destination."
        case .reverseDynamic: "Use this SOCKS proxy on the server. This Mac connects to destinations chosen by remote clients."
        case .dynamic: "Use the local SOCKS proxy. Each client chooses its destination."
        }
    }
}

private struct ForwardPath: View {
    let type: ForwardType
    let host: String

    var body: some View {
        HStack(spacing: 6) {
            if type.listensRemotely {
                node("server.rack", "Remote listener", host)
                arrow
                node("laptopcomputer", "This Mac", "SSH")
                arrow
                node("network", type.isDynamic ? "Chosen by client" : "Local destination", nil)
            } else {
                node("laptopcomputer", "This Mac", type == .dynamic ? "SOCKS" : nil)
                arrow
                node("server.rack", "SSH Server", host)
                arrow
                node("network", type == .dynamic ? "Chosen by client" : "Destination", nil)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private var arrow: some View {
        HStack(spacing: -4) {
            Line().stroke(style: StrokeStyle(lineWidth: 1.3, dash: [5, 4])).frame(height: 1)
            Image(systemName: "chevron.right").font(.caption.bold())
        }
        .foregroundStyle(.orange)
        .frame(minWidth: 22, idealWidth: 56, maxWidth: 76)
    }

    private func node(_ symbol: String, _ label: LocalizedStringKey, _ value: String?) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.orange)
            Text(label).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let value {
                Text(value).font(.callout.weight(.medium)).lineLimit(1)
                    .truncationMode(.middle).help(value)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: .init(x: rect.minX, y: rect.midY))
                path.addLine(to: .init(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

private extension PortMapping {
    var copyAddress: String {
        switch forward {
        case .local: localAddress
        case .remote: listener
        case .dynamic, .reverseDynamic: "socks5h://\(proxyAddress)"
        }
    }

    var destination: String {
        switch forward {
        case .local: "\(remoteHost):\(remotePort)"
        case .remote: "\(localHost):\(localPort)"
        case .dynamic, .reverseDynamic: String(localized: "Chosen by client")
        }
    }
}

private struct ConnectionModePicker: View {
    @Binding var useAlias: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            option("Host", alias: false)
            option("SSH Alias", alias: true)
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .onMoveCommand { direction in
            if direction == .left { useAlias = false }
            if direction == .right { useAlias = true }
        }
    }

    private func option(_ title: LocalizedStringKey, alias: Bool) -> some View {
        let selected = useAlias == alias
        return Button {
            useAlias = alias
        } label: {
            Text(title)
                .font(.body.weight(selected ? .medium : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(minWidth: 74, minHeight: 24)
                .padding(.horizontal, 4)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.white.opacity(colorScheme == .dark ? 0.16 : 1))
                            .shadow(color: .black.opacity(0.14), radius: 1.5, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
struct TunnelEditor: View {
    private var isNew: Bool { original == nil }
    let save: (Tunnel, UUID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(TunnelManager.self) private var tunnelManager
    @State private var groupID: UUID?
    private enum Tab { case general, mappings, advanced }
    @State private var tab: Tab
    @FocusState private var focusedField: Field?
    @State private var editedTunnel: Tunnel
    private let original: Tunnel?
    private let focusedMappingID: UUID?
    @State private var showExtraOptions: Bool
    @State private var showLocalCommand: Bool
    @State private var showCustomCommand: Bool
    @State private var showControlPath: Bool
    @State private var isAliasPickerPresented = false
    enum Field: Hashable {
        case name, host, port, identityFile, alias
        case mappingLocalHost(UUID), mappingLocalPort(UUID)
        case mappingRemoteHost(UUID), mappingRemotePort(UUID)
        case connectTimeout, aliveInterval, aliveCountMax
        case proxyJump, extraOptions
        case localCommand
        case customCommand
        case controlPath
    }

    init(tunnel: Tunnel, groupID: UUID?, original: Tunnel?, focusedMappingID: UUID?, save: @escaping (Tunnel, UUID?) -> Void) {
        self._tab = State(initialValue: focusedMappingID == nil ? .general : .mappings)
        self.original = original
        self.focusedMappingID = focusedMappingID
        self.save = save
        self._groupID = State(initialValue: groupID)
        let draft = tunnel.expandedReverseProxy
        self._editedTunnel = State(initialValue: draft)
        self._showExtraOptions = State(initialValue: !(draft.extraOptions ?? "").isEmpty)
        self._showLocalCommand = State(initialValue: !(tunnel.localCommand ?? "").isEmpty)
        self._showCustomCommand = State(initialValue: !(tunnel.customCommand ?? "").isEmpty)
        self._showControlPath = State(initialValue: !(tunnel.controlPath ?? "").isEmpty)
    }

    /// Local ports this tunnel shares with others — checked against the live
    /// edits so the warning updates as you type a port number.
    private var portConflicts: [(port: Int, names: [String])] {
        tunnelManager.localPortConflicts(for: editedTunnel)
            .sorted { $0.key < $1.key }
            .map { (port: $0.key, names: $0.value) }
    }

    private var connectionError: String? {
        if editedTunnel.host.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("-") {
            return String(localized: "Host or alias cannot start with a hyphen.")
        }
        if !editedTunnel.useAlias && !(1...65535).contains(editedTunnel.port) {
            return String(localized: "SSH port must be between 1 and 65535.")
        }
        return nil
    }

    private var validationError: String? {
        if let connectionError { return connectionError }
        if let error = editedTunnel.mappingError { return error }
        return tunnelManager.activePortConflict(for: editedTunnel)
    }

    private var savedTunnel: Tunnel {
        guard let original else { return editedTunnel }
        return editedTunnel.preservingReverseOption(from: original)
    }

    private var willReconnect: Bool {
        guard let original else { return false }
        return tunnelManager.status(for: original) != .disconnected && !original.hasSameConnection(as: savedTunnel)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? "New Tunnel" : "Edit Tunnel")
                .font(.headline)
                .padding(.top, 14)
            HStack(spacing: 0) {
                tabButton("General", .general)
                tabButton("Port Mappings", .mappings)
                tabButton("Advanced", .advanced)
            }
            .padding(2)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 10)
            ScrollViewReader { proxy in
                fields
                    .onAppear {
                        if let focusedMappingID {
                            proxy.scrollTo(focusedMappingID, anchor: .center)
                            focusedField = editedTunnel.portMappings.first(where: { $0.id == focusedMappingID })?.forward.listensRemotely == true
                                ? .mappingRemotePort(focusedMappingID) : .mappingLocalPort(focusedMappingID)
                        } else if isNew { focusedField = .name }
                    }
                    .onChange(of: editedTunnel.portMappings.count) { old, new in
                        if new > old, let id = editedTunnel.portMappings.last?.id {
                            proxy.scrollTo(id, anchor: .center)
                            focusedField = .mappingLocalPort(id)
                        }
                    }
            }
            Divider()
            HStack {
                if let validationError {
                    Button { tab = connectionError == nil ? .mappings : .general } label: {
                        Label(validationError, systemImage: "exclamationmark.triangle.fill")
                    }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                        .help(validationError)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(willReconnect ? "Save and Reconnect" : "Save") {
                    editedTunnel.name = editedTunnel.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    editedTunnel.host = editedTunnel.host.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(savedTunnel, groupID)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(validationError != nil || editedTunnel.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          editedTunnel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .tint(.orange)
        .frame(width: 580, height: min(570, (NSScreen.main?.visibleFrame.height ?? 700) - 100))
    }

    private func tabButton(_ title: LocalizedStringKey, _ value: Tab) -> some View {
        Button { tab = value } label: {
            Text(title)
                .padding(.horizontal, 17)
                .frame(height: 26)
                .background {
                    if tab == value {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }

    private var fields: some View {
        Form {
            switch tab {
            case .general: generalSettings
            case .mappings: mappingSettings
            case .advanced: advancedSettings
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private var generalSettings: some View {
        Section {
            TextField("Name", text: $editedTunnel.name)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .name)
            Picker("Group", selection: $groupID) {
                Text("Ungrouped").tag(nil as UUID?)
                ForEach(tunnelManager.items.compactMap(\.divider)) { divider in
                    Text(divider.title.isEmpty ? String(localized: "New group") : divider.title)
                        .tag(Optional(divider.id))
                }
            }
            Button { tab = .mappings } label: {
                HStack {
                    Text("Port Mappings")
                    Spacer()
                    Text(editedTunnel.mappingsSummary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        Section {
            LabeledContent("Mode") {
                ConnectionModePicker(useAlias: $editedTunnel.useAlias)
            }

            if editedTunnel.useAlias {
                LabeledContent("Alias") {
                    HStack(spacing: 4) {
                        TextField("my-server", text: $editedTunnel.host)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .focused($focusedField, equals: .alias)

                        Button {
                            isAliasPickerPresented = true
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .help("Choose an alias from ~/.ssh/config")
                        .popover(isPresented: $isAliasPickerPresented) {
                            SSHConfigAliasPicker(
                                selectedAlias: $editedTunnel.host,
                                isPresented: $isAliasPickerPresented
                            )
                        }
                    }
                }

                .help("Uses ~/.ssh/config alias (no -i flag needed)")
            } else {
                LabeledContent("Host") {
                    HStack(spacing: 4) {
                        TextField("user@server.com", text: $editedTunnel.host)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .focused($focusedField, equals: .host)
                        Text(":")
                            .foregroundStyle(.secondary)
                        TextField("Port", text: $editedTunnel.port.portText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 70)
                            .labelsHidden()
                            .focused($focusedField, equals: .port)
                    }
                }

                TextField("Identity File (optional)", text: Binding(
                    get: { editedTunnel.identityFile ?? "" },
                    set: { editedTunnel.identityFile = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .identityFile)

                Text("e.g., ~/.ssh/id_rsa")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("Jump host", text: Binding(
                get: { editedTunnel.proxyJump ?? "" },
                set: { editedTunnel.proxyJump = $0.isEmpty ? nil : $0 }
            ), prompt: Text("e.g. bastion.example.com"))
            .textFieldStyle(.roundedBorder)
            .focused($focusedField, equals: .proxyJump)
            .help("Optional — routes the login through a bastion to reach the host. Only a login path, not the data flow; -L/-R targets still resolve from the final host. A jump-host-specific key/user goes in ~/.ssh/config. Format: user@host[:port][,user@host2…]")
        } header: {
            Text("SSH Connection")
        }

        Section {
            Toggle("Auto-connect on launch", isOn: $editedTunnel.autoConnect)
        } header: {
            Text("Options")
        }
    }

    @ViewBuilder
    private var mappingSettings: some View {
        Section {
            PortMappingEditor.columnHeaders
            ForEach(editedTunnel.portMappings) { mapping in
                PortMappingEditor(
                    mapping: binding(for: mapping),
                    focusedField: $focusedField,
                    canRemove: editedTunnel.portMappings.count > 1,
                    onRemove: { removeMapping(mapping.id) }
                )
            }

            ForEach(validationError == nil ? portConflicts : [], id: \.port) { conflict in
                Label(
                    "Local port \(String(conflict.port)) is also used by \(conflict.names.joined(separator: ", ")). Only one tunnel can bind a port at a time.",
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.orange)
                .font(.caption)
            }
        } header: {
            HStack {
                Text("Port Forwarding")
                Spacer()
                Button { editedTunnel.appendMapping(avoiding: tunnelManager.tunnels) } label: {
                    Label("Add Port Mapping", systemImage: "plus")
                }
                .buttonStyle(.borderless)
            }
        } footer: {
            Text("Reverse types listen on the server. Other types listen on this Mac.")
        }
        ExtraReverseForwards(tunnel: editedTunnel)
    }

    @ViewBuilder
    private var advancedSettings: some View {
        Section {
            LabeledContent("Connect Timeout") {
                HStack(spacing: 4) {
                    TextField("Connect Timeout", text: Binding(
                        get: { editedTunnel.connectTimeout.map(String.init) ?? "" },
                        set: { editedTunnel.connectTimeout = Int($0) }
                    ), prompt: Text("off"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 70)
                    .focused($focusedField, equals: .connectTimeout)
                    .help("Seconds ssh waits to establish the connection before giving up. Blank = wait indefinitely.")
                    Text("sec").foregroundStyle(.secondary).frame(minWidth: 24, alignment: .leading)
                }
            }

            LabeledContent("Alive Interval") {
                HStack(spacing: 4) {
                    TextField("Alive Interval", text: Binding(
                        get: { editedTunnel.serverAliveInterval.map(String.init) ?? "" },
                        set: { editedTunnel.serverAliveInterval = Int($0) }
                    ), prompt: Text("\(Tunnel.defaultServerAliveInterval)"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 70)
                    .focused($focusedField, equals: .aliveInterval)
                    .help("Seconds between keepalive probes that detect a dead connection. Blank uses the default (\(Tunnel.defaultServerAliveInterval)).")
                    Text("sec").foregroundStyle(.secondary).frame(minWidth: 24, alignment: .leading)
                }
            }

            LabeledContent("Alive Count Max") {
                TextField("Alive Count Max", text: Binding(
                    get: { editedTunnel.serverAliveCountMax.map(String.init) ?? "" },
                    set: { editedTunnel.serverAliveCountMax = Int($0) }
                ), prompt: Text("\(Tunnel.defaultServerAliveCountMax)"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(width: 70)
                .padding(.trailing, 28)
                .focused($focusedField, equals: .aliveCountMax)
                .help("Drop the connection after this many missed keepalive probes. Blank uses the default (\(Tunnel.defaultServerAliveCountMax)).")
            }
        } header: {
            Text("Connection Resilience")
        } footer: {
            Text("Leave fields blank to use the defaults shown. Connection timeout is off by default.")
        }

        Section {
            Toggle("Compression", isOn: $editedTunnel.compression)
                .help("Compress the data stream (-C). Can help on slow links; costs CPU.")

            VStack(alignment: .leading, spacing: 2) {
                Toggle("Survive brief network drops", isOn: $editedTunnel.disableTCPKeepAlive)
                    .help("Sets TCPKeepAlive=no, so a short outage doesn't tear the connection down at the TCP layer; the Alive Interval probes above handle liveness instead.")
                Text("Keeps the tunnel up through short outages instead of dropping immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Toggle("Skip host key check", isOn: $editedTunnel.skipHostKeyCheck)
                    .help("Sets StrictHostKeyChecking=no and UserKnownHostsFile=/dev/null.")
                Text("For hosts recreated on the same address. Disables protection against a changed/spoofed host — use only on trusted networks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            DisclosureGroup(isExpanded: $showExtraOptions) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Extra SSH options", text: Binding(
                        get: { editedTunnel.extraOptions ?? "" },
                        set: { editedTunnel.extraOptions = $0.isEmpty ? nil : $0 }
                    ), prompt: Text("e.g. -o ConnectTimeout=5"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focusedField, equals: .extraOptions)
                    .help("Appended to the ssh command as-is, before the host. Split on spaces, so quoted values containing spaces won't survive.")
                    Text("Separate additional SSH options with spaces.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            } label: {
                Text("Extra SSH options")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showExtraOptions.toggle() } }
            }

            DisclosureGroup(isExpanded: $showLocalCommand) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Run command on connect", text: Binding(
                        get: { editedTunnel.localCommand ?? "" },
                        set: { editedTunnel.localCommand = $0.isEmpty ? nil : $0 }
                    ), prompt: Text("e.g. open http://localhost:8080"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focusedField, equals: .localCommand)
                    .help("Adds -o PermitLocalCommand=yes -o LocalCommand=<value>. ssh waits for the command to finish before serving the tunnel, so end long-running commands with &.")

                    Text("Runs on this Mac through your shell each time the tunnel connects, including auto-reconnects.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            } label: {
                Text("Run command on connect")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showLocalCommand.toggle() } }
            }

            DisclosureGroup(isExpanded: $showControlPath) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Reuse existing SSH connection", text: Binding(
                        get: { editedTunnel.controlPath ?? "" },
                        set: { editedTunnel.controlPath = $0.isEmpty ? nil : $0 }
                    ), prompt: Text("e.g. ~/.ssh/master-myhost.sock"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focusedField, equals: .controlPath)
                    .help("Sets -o ControlPath=<value>. The forward attaches to the master connection behind this socket instead of authenticating itself. The app never creates a master; without a live one, connecting fails with a visible reason.")

                    Text("For servers needing an interactive login (password, TOTP, Duo) the app can't answer: log in once in a terminal with  ssh -M -S <this path> -fN <host>  and answer the prompts there. While that master lives, this tunnel connects and auto-reconnects through it with no prompts; when it dies, reconnect it in the terminal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            } label: {
                Text("Reuse existing SSH connection")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showControlPath.toggle() } }
            }

            DisclosureGroup(isExpanded: $showCustomCommand) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Custom SSH command", text: Binding(
                        get: { editedTunnel.customCommand ?? "" },
                        set: { editedTunnel.customCommand = $0.isEmpty ? nil : $0 }
                    ), prompt: Text("e.g. /opt/homebrew/bin/tsh ssh"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focusedField, equals: .customCommand)
                    .help("Replaces /usr/bin/ssh. First word is the executable, the rest lead the arguments. Only -N, the port forwards, Extra SSH options, and the host are passed — identity, port, and the app's OpenSSH -o options are skipped, since a non-OpenSSH client may reject them.")

                    Text("Runs this instead of /usr/bin/ssh — any client that accepts OpenSSH-style -N/-L/-R/-D flags works (Teleport's tsh ssh, cloud CLI ssh wrappers, …). Passes only -N, the forwards, Extra SSH options, and the host — add anything else your command supports to Extra SSH options. Auth prompts can't be answered here, so log in (e.g. tsh login) in a terminal first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            } label: {
                Text("Custom SSH command")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showCustomCommand.toggle() } }
            }
        }
    }

    // A text field can still read its binding while SwiftUI removes its row.
    // Keep the last value available and never write through a stale array index.
    private func binding(for mapping: PortMapping) -> Binding<PortMapping> {
        Binding(
            get: { editedTunnel.portMappings.first { $0.id == mapping.id } ?? mapping },
            set: { value in
                guard let index = editedTunnel.portMappings.firstIndex(where: { $0.id == mapping.id }) else { return }
                editedTunnel.portMappings[index] = value
            }
        )
    }

    private func removeMapping(_ id: UUID) {
        editedTunnel.portMappings.removeAll { $0.id == id }
    }
}

// Keep an empty or invalid edit invalid instead of silently saving the previous port.
private extension Binding where Value == Int {
    var portText: Binding<String> {
        Binding<String>(
            get: { wrappedValue == 0 ? "" : String(wrappedValue) },
            set: { wrappedValue = Int($0) ?? 0 }
        )
    }
}

/// Read-only lookup of the network service that currently holds the default
/// route, used only to fill in the service name in the copy-paste system-proxy
/// commands. Never modifies any setting.
private enum NetworkServiceDetector {
    static func activeService() -> String? {
        guard let route = run("/sbin/route", ["-n", "get", "default"]),
              let interfaceLine = route.components(separatedBy: "\n")
                  .first(where: { $0.contains("interface:") }),
              let device = interfaceLine.split(separator: ":").last
                  .map({ $0.trimmingCharacters(in: .whitespaces) }),
              !device.isEmpty,
              let order = run("/usr/sbin/networksetup", ["-listnetworkserviceorder"])
        else { return nil }

        // networksetup pairs a name line "(1) Wi-Fi" with a device line
        // "(Hardware Port: Wi-Fi, Device: en0)" — take the name line above
        // the line matching the default route's device.
        let lines = order.components(separatedBy: "\n")
        for (index, line) in lines.enumerated()
        where index > 0 && line.contains("Device: \(device))") {
            let nameLine = lines[index - 1]
            if let parenEnd = nameLine.range(of: ") ") {
                return String(nameLine[parenEnd.upperBound...])
            }
        }
        // Default route on a non-service interface, e.g. a VPN's utun.
        return nil
    }

    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private struct SSHConfigAliasPicker: View {
    @Binding var selectedAlias: String
    @Binding var isPresented: Bool
    @State private var aliases: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Aliases in ~/.ssh/config")
                    .font(.headline)

                Spacer()

                Button {
                    refreshAliases()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh aliases")
            }

            if aliases.isEmpty {
                Text("No aliases found in ~/.ssh/config")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(aliases, id: \.self) { alias in
                            Button(alias) {
                                selectedAlias = alias
                                isPresented = false
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                    }
                }
                .frame(height: listHeight)
            }
        }
        .padding()
        .frame(width: 260)
        .onAppear(perform: refreshAliases)
    }

    private func refreshAliases() {
        aliases = SSHConfigAliasScanner.aliases()
    }

    private var listHeight: CGFloat {
        min(max(CGFloat(aliases.count) * 30, 30), 240)
    }
}

struct PortMappingEditor: View {
    @Binding var mapping: PortMapping
    @FocusState.Binding var focusedField: TunnelEditor.Field?
    let canRemove: Bool
    let onRemove: () -> Void

    private static let typeWidth: CGFloat = 136

    static var columnHeaders: some View {
        HStack(spacing: 8) {
            Text("Forward type").frame(width: typeWidth, alignment: .leading)
            Text("Listening address").frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 14, height: 1)
            Text("Target address").frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 16, height: 1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private func title(_ type: ForwardType) -> LocalizedStringKey {
        switch type {
        case .local: "Local forward"
        case .remote: "Reverse forward"
        case .dynamic: "Local SOCKS"
        case .reverseDynamic: "Reverse SOCKS"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Forward type", selection: $mapping.forward) {
                    ForEach(ForwardType.allCases, id: \.self) { type in
                        Text(title(type)).tag(type)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 3) {
                    Text(title(mapping.forward)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .frame(width: Self.typeWidth, height: 25)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: Self.typeWidth)
            .help(mapping.forward.explanation)
            .accessibilityLabel("Forward type")
            .accessibilityValue(Text(title(mapping.forward)))

            endpoint(local: !mapping.forward.listensRemotely, listening: true)
            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            if mapping.forward.isDynamic {
                Text("Chosen by client")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                endpoint(local: mapping.forward.listensRemotely, listening: false)
            }
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .disabled(!canRemove)
            .help("Remove")
        }
    }

    private func endpoint(local: Bool, listening: Bool) -> some View {
        let label: LocalizedStringKey = local
            ? (listening ? "Local listener" : "Local destination")
            : (listening ? "Remote listener" : "Remote destination")
        return HStack(spacing: 3) {
            TextField("Host", text: local ? $mapping.localHost : $mapping.remoteHost)
                .focused($focusedField, equals: local ? .mappingLocalHost(mapping.id) : .mappingRemoteHost(mapping.id))
                .accessibilityLabel(Text("\(Text(label)) \(Text("Host"))"))
            Text(":").foregroundStyle(.secondary)
            TextField("Port", text: (local ? $mapping.localPort : $mapping.remotePort).portText)
                .frame(width: 56)
                .focused($focusedField, equals: local ? .mappingLocalPort(mapping.id) : .mappingRemotePort(mapping.id))
                .accessibilityLabel(Text("\(Text(label)) \(Text("Port"))"))
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: .infinity)
        .help(Text(label))
    }
}

struct UsageRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .leading)

            Text(value)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)

            Spacer()

            CopyButton(value: value)
        }
    }
}

private struct CopyButton: View {
    let value: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(copied ? .green : .secondary)
        .help("Copy to clipboard")
    }
}

#Preview {
    TunnelDetailView(tunnel: Tunnel(
        name: "Test Tunnel",
        host: "user@example.com",
        port: 22,
        portMappings: [
            PortMapping(localPort: 8080, remotePort: 8080),
            PortMapping(localPort: 5432, remotePort: 5432)
        ]
    ), notificationsEnabled: .constant(false)) { _, _ in }
    .environment(TunnelManager())
    .frame(width: 500, height: 700)
}
