import SwiftUI

@MainActor
struct TunnelListView: View {
    @Environment(TunnelManager.self) private var tunnelManager
    @Binding var selection: UUID?

    @Binding var search: String

    private var visibleItems: [SidebarItem] {
        guard !search.isEmpty else { return tunnelManager.items }
        var result: [SidebarItem] = []
        var group: GroupDivider?
        var includeGroup = false
        for item in tunnelManager.items {
            if let divider = item.divider {
                group = divider
                includeGroup = divider.title.localizedCaseInsensitiveContains(search)
                if includeGroup { result.append(item) }
            } else if let tunnel = item.tunnel,
                      includeGroup || matches(tunnel) {
                if !includeGroup, let divider = group {
                    result.append(.divider(divider))
                    group = nil
                }
                result.append(item)
            }
        }
        return result
    }

    private func matches(_ tunnel: Tunnel) -> Bool {
        let fields = [tunnel.name, tunnel.host, tunnel.mappingsSummary, tunnel.proxyJump ?? ""]
        return fields.contains { $0.localizedCaseInsensitiveContains(search) }
            || tunnel.portMappings.contains {
                ($0.forward != .reverseDynamic && $0.localHost.localizedCaseInsensitiveContains(search))
                    || ($0.forward != .dynamic && $0.remoteHost.localizedCaseInsensitiveContains(search))
            }
    }

    var body: some View {
        List(selection: $selection) {
            ForEach(visibleItems) { item in
                switch item {
                case .tunnel(let tunnel):
                    TunnelRow(tunnel: tunnel)
                        .tag(tunnel.id)
                        .contextMenu {
                            Button {
                                tunnelManager.moveItemUp(id: tunnel.id)
                            } label: {
                                Label("Move Up", systemImage: "arrow.up")
                            }
                            .disabled(!tunnelManager.canMoveUp(id: tunnel.id))

                            Button {
                                tunnelManager.moveItemDown(id: tunnel.id)
                            } label: {
                                Label("Move Down", systemImage: "arrow.down")
                            }
                            .disabled(!tunnelManager.canMoveDown(id: tunnel.id))

                            Divider()

                            Button {
                                let clone = tunnelManager.cloneTunnel(tunnel)
                                search = ""
                                selection = clone.id
                            } label: {
                                Label("Clone", systemImage: "doc.on.doc")
                            }

                            Button {
                                let divider = tunnelManager.addDivider(after: tunnel.id)
                                search = ""
                                selection = divider.id
                            } label: {
                                Label("Add Divider Below", systemImage: "rectangle.dashed")
                            }

                            Divider()

                            Button(role: .destructive) {
                                if selection == tunnel.id { selection = nil }
                                tunnelManager.deleteTunnel(tunnel)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                case .divider(let divider):
                    DividerRow(divider: divider)
                        .tag(divider.id)
                        .contextMenu {
                            Button {
                                tunnelManager.moveItemUp(id: divider.id)
                            } label: {
                                Label("Move Up", systemImage: "arrow.up")
                            }
                            .disabled(!tunnelManager.canMoveUp(id: divider.id))

                            Button {
                                tunnelManager.moveItemDown(id: divider.id)
                            } label: {
                                Label("Move Down", systemImage: "arrow.down")
                            }
                            .disabled(!tunnelManager.canMoveDown(id: divider.id))

                            Divider()

                            Button(role: .destructive) {
                                if selection == divider.id { selection = nil }
                                tunnelManager.deleteDivider(divider.id)
                            } label: {
                                Label("Delete Divider", systemImage: "trash")
                            }
                        }
                }
            }
            .onMove { source, destination in
                if search.isEmpty { tunnelManager.moveItems(from: source, to: destination) }
            }
            .onDelete(perform: deleteItems)
            .moveDisabled(!search.isEmpty)
        }
        // Switching between filtered rows and the full, reorderable list
        // changes indices. Keep the selection by ID without reusing stale rows.
        .id(search.isEmpty)
        .listStyle(.sidebar)
    }

    private func deleteItems(at offsets: IndexSet) {
        // Resolve items before mutating, since deletes shift indices.
        let items = visibleItems
        let targets = offsets.map { items[$0] }
        for item in targets {
            if selection == item.id { selection = nil }
            switch item {
            case .tunnel(let tunnel):
                tunnelManager.deleteTunnel(tunnel)
            case .divider(let divider):
                tunnelManager.deleteDivider(divider.id)
            }
        }
    }
}

@MainActor
struct TunnelRow: View {
    let tunnel: Tunnel
    @Environment(TunnelManager.self) private var tunnelManager

    private var lastError: String? {
        tunnelManager.lastError(for: tunnel)
    }

    var body: some View {
        HStack(spacing: 8) {
            StatusIndicator(status: tunnelManager.status(for: tunnel), size: 8, isFailed: lastError != nil)

            VStack(alignment: .leading, spacing: 2) {
                Text(tunnel.name)
                    .fontWeight(.medium)
                    .lineLimit(1)

                TunnelSubtitle(tunnel: tunnel)
            }
        }
        .padding(.vertical, 7)
        .help(lastError ?? "")
    }
}

/// A standalone group divider row. Select it to edit its name in the detail
/// pane; reorder it with the ↑↓ buttons or by dragging.
@MainActor
struct DividerRow: View {
    let divider: GroupDivider
    @Environment(TunnelManager.self) private var tunnelManager

    private var members: [Tunnel] {
        tunnelManager.items.drop(while: { $0.id != divider.id }).dropFirst()
            .prefix(while: { $0.divider == nil }).compactMap(\.tunnel)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.horizontal.3")
                .font(.caption2)
                .foregroundStyle(.tertiary)

            if divider.title.isEmpty {
                Text("New group")
                    .font(.caption2)
                    .italic()
                    .foregroundStyle(.tertiary)
            } else {
                Text(divider.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()
            Text(verbatim: "\(members.filter { tunnelManager.status(for: $0) == .connected }.count) / \(members.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.top, 10)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
    }
}

#Preview {
    TunnelListView(selection: .constant(nil), search: .constant(""))
        .environment(TunnelManager())
        .frame(width: 250)
}
