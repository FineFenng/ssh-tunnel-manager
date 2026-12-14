import SwiftUI
import ServiceManagement
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "SSHTunnelManager",
    category: "ContentView"
)

@MainActor
struct ContentView: View {
    @Environment(TunnelManager.self) private var tunnelManager
    @State private var selectedID: UUID?
    private struct EditorDraft: Identifiable {
        let tunnel: Tunnel
        var focusedMappingID: UUID?
        var id: UUID { tunnel.id }
    }

    @State private var editor: EditorDraft?
    @State private var search = ""
    @State private var confirmDeletion = false
    @State private var showPreferences = false
    @State private var notificationsEnabled = TunnelNotification.isEnabled

    private var selectedItem: SidebarItem? {
        guard let id = selectedID else { return nil }
        return tunnelManager.items.first { $0.id == id }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("All Tunnels").font(.headline)
                        let count = tunnelManager.tunnels.filter { tunnelManager.status(for: $0) == .connected }.count
                        Text("\(count) of \(tunnelManager.tunnels.count) connected")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { newTunnel() } label: { Image(systemName: "plus.circle").font(.title2) }
                        .buttonStyle(.borderless)
                        .help("Add new tunnel")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                TunnelListView(selection: $selectedID, search: $search)
                Divider()

                HStack {
                    Button {
                        showPreferences.toggle()
                    } label: {
                        Label("Preferences", systemImage: "gearshape")
                            .font(.caption)
                    }
                    .popover(isPresented: $showPreferences, arrowEdge: .bottom) {
                        AppPreferencesView(notificationsEnabled: $notificationsEnabled)
                    }

                    Spacer()

                    if let id = selectedID {
                        Button { tunnelManager.moveItemUp(id: id) } label: { Image(systemName: "arrow.up") }
                            .disabled(!tunnelManager.canMoveUp(id: id)).help("Move Up")
                        Button { tunnelManager.moveItemDown(id: id) } label: { Image(systemName: "arrow.down") }
                            .disabled(!tunnelManager.canMoveDown(id: id)).help("Move Down")
                    }
                    Button {
                        let divider = tunnelManager.addDivider(after: selectedID)
                        search = ""
                        selectedID = divider.id
                    } label: { Image(systemName: "folder.badge.plus") }
                    .help("Add a group divider")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .navigationSplitViewColumnWidth(min: 212, ideal: 266, max: 350)
        } detail: {
            if let item = selectedItem {
                switch item {
                case .tunnel(let tunnel):
                    TunnelDetailView(tunnel: tunnel, notificationsEnabled: $notificationsEnabled) { draft, mappingID in
                        editor = EditorDraft(tunnel: draft, focusedMappingID: mappingID)
                    }
                    .id(tunnel.id)
                    .navigationTitle(tunnel.name)
                    .navigationSubtitle(subtitle(for: tunnel))
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        HStack(spacing: 14) {
                            Button {
                                let clone = tunnelManager.cloneTunnel(tunnel)
                                search = ""
                                selectedID = clone.id
                            } label: { Label("Clone Tunnel", systemImage: "doc.on.doc") }
                            Button(role: .destructive) { confirmDeletion = true } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete")
                            Spacer()
                            Button { editor = EditorDraft(tunnel: tunnel) } label: {
                                Label("Edit", systemImage: "slider.horizontal.3")
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(.bar)
                        .overlay(alignment: .top) { Divider() }
                        .confirmationDialog("Delete this tunnel?", isPresented: $confirmDeletion) {
                            Button("Delete", role: .destructive) { deleteSelected(item) }
                        } message: { Text(tunnel.name) }
                    }
                case .divider(let divider):
                    DividerDetailView(divider: divider)
                        .id(divider.id)
                        .toolbar {
                            Button(role: .destructive) { deleteSelected(item) } label: {
                                Label("Delete Divider", systemImage: "trash")
                            }
                        }
                }
            } else {
                ContentUnavailableView {
                    Label("Nothing Selected", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("Select a tunnel or divider from the sidebar, or create a new one.")
                } actions: {
                    Button("Add Tunnel") {
                        newTunnel()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .tint(.orange)
        .searchable(text: $search, placement: .toolbar, prompt: "Search tunnels")
        .onChange(of: selectedID) { confirmDeletion = false }
        .onChange(of: tunnelManager.newTunnelRequested, initial: true) { _, requested in
            if requested {
                if editor == nil { newTunnel() }
                tunnelManager.newTunnelRequested = false
            }
        }
        .onChange(of: tunnelManager.items.isEmpty, initial: true) { _, empty in
            if !empty && selectedID == nil { selectedID = tunnelManager.tunnels.first?.id }
        }
        .sheet(item: $editor) { draft in
            let tunnel = draft.tunnel
            TunnelEditor(tunnel: tunnel,
                         groupID: selectedItem?.divider?.id ?? tunnelManager.items.groupID(containing: selectedID),
                         original: tunnelManager.tunnels.first { $0.id == tunnel.id },
                         focusedMappingID: draft.focusedMappingID) { saved, group in
                tunnelManager.saveTunnel(saved, in: group)
                search = ""
                selectedID = saved.id
            }
        }
    }

    private func subtitle(for tunnel: Tunnel) -> String {
        let groupID = tunnelManager.items.groupID(containing: tunnel.id)
        let group = tunnelManager.items.first { $0.id == groupID }?.divider?.title ?? ""
        let mappingCount = tunnel.expandedReverseProxy.portMappings.count
        let count = mappingCount == 1 ? String(localized: "1 mapping") : String(localized: "\(mappingCount) mappings")
        return group.isEmpty ? count : "\(group)  ·  \(count)"
    }

    private func newTunnel() {
        editor = EditorDraft(tunnel: Tunnel(portMappings: [Tunnel.availableMapping(avoiding: tunnelManager.tunnels)]))
    }

    private func deleteSelected(_ item: SidebarItem) {
        selectedID = nil
        switch item {
        case .tunnel(let tunnel):
            tunnelManager.deleteTunnel(tunnel)
        case .divider(let divider):
            tunnelManager.deleteDivider(divider.id)
        }
    }
}

/// Detail pane for a group divider.
@MainActor
struct DividerDetailView: View {
    let divider: GroupDivider
    @Environment(TunnelManager.self) private var tunnelManager
    @FocusState private var focused: Bool
    @State private var name: String

    init(divider: GroupDivider) {
        self.divider = divider
        self._name = State(initialValue: divider.title)
    }

    var body: some View {
        Form {
            Section {
                TextField("Group name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { save() }
            } header: {
                Text("Group")
            } footer: {
                Text("Shown as a divider in the sidebar and as a section with a master toggle in the menu bar. Leave empty for an unnamed divider.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .onChange(of: focused) { _, isFocused in
            // Auto-save when the field loses focus.
            if !isFocused { save() }
        }
        .onChange(of: divider) { _, newValue in
            // A different divider was selected — load its name.
            name = newValue.title
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save") { save() }
                    .disabled(name == divider.title)
            }
        }
    }

    private func save() {
        guard name != divider.title else { return }
        tunnelManager.renameDivider(divider.id, title: name)
    }
}

/// App-level preferences shown in a popover from the sidebar footer, so the
/// always-visible UI stays a single button instead of a row of checkboxes.
@MainActor
struct AppPreferencesView: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var soundsEnabled = TunnelSound.isEnabled
    @Binding var notificationsEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preferences")
                .font(.headline)

            Toggle("Launch at Login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    do {
                        if newValue {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        logger.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
                        launchAtLogin = !newValue
                    }
                }

            Divider()

            Toggle("Play a sound on connect / disconnect", isOn: $soundsEnabled)
                .onChange(of: soundsEnabled) { _, newValue in
                    TunnelSound.isEnabled = newValue
                }

            Toggle("Show a notification on connect / disconnect", isOn: $notificationsEnabled)
                .onChange(of: notificationsEnabled) { _, newValue in
                    TunnelNotification.isEnabled = newValue
                    if newValue {
                        // Request permission only when the user opts in, not at launch.
                        TunnelNotification.requestAuthorizationIfNeeded()
                    }
                }
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}

#Preview {
    ContentView()
        .environment(TunnelManager())
}
