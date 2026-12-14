import SwiftUI

@MainActor
struct MenuBarView: View {
    @Environment(TunnelManager.self) private var tunnelManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("SSH Tunnel Manager").fontWeight(.semibold)
                Spacer()
                Text("\(tunnelManager.tunnels.filter { tunnelManager.status(for: $0) == .connected }.count) connected")
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            if tunnelManager.tunnels.isEmpty {
                Text("No tunnels configured")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            } else {
                let limit = min(520, (NSScreen.main?.visibleFrame.height ?? 720) - 180)
                ViewThatFits(in: .vertical) {
                    groups.fixedSize(horizontal: false, vertical: true)
                    ScrollView { groups }.frame(height: limit)
                }
                .frame(maxHeight: limit)
                // MenuBarExtra asks for the minimum size. Keep the list at its
                // ideal height so a flexible scroll view cannot collapse to zero.
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .padding(.vertical, 4)

            Button {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate()
            } label: {
                HStack {
                    Image(systemName: "sidebar.left")
                    Text("Manage Tunnels")
                    Spacer()
                    Text("⌘,")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(",", modifiers: .command)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack {
                    Image(systemName: "power")
                    Text("Quit")
                    Spacer()
                    Text("⌘Q")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .tint(.orange)
        .frame(width: 336)
        // After the sizing modifiers, so the resizer sees the final footprint.
        .background(MenuBarWindowResizer())
    }

    private var groups: some View {
        VStack(spacing: 0) {
            ForEach(tunnelManager.items.grouped()) { group in
                GroupHeaderRow(title: group.title ?? "", tunnels: group.tunnels)
                ForEach(group.tunnels) { tunnel in
                    TunnelMenuItem(tunnel: tunnel)
                }
            }
        }
    }
}

@MainActor
struct TunnelMenuItem: View {
    let tunnel: Tunnel
    @Environment(TunnelManager.self) private var tunnelManager

    private var status: ConnectionStatus {
        tunnelManager.status(for: tunnel)
    }

    private var isOn: Bool {
        status == .connected || status == .connecting
    }

    private var lastError: String? {
        tunnelManager.lastError(for: tunnel)
    }

    var body: some View {
        HStack(spacing: 10) {
            StatusIndicator(status: status, size: 8, isFailed: lastError != nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(tunnel.name).fontWeight(.medium).lineLimit(1)
                TunnelSubtitle(tunnel: tunnel)
            }
            Spacer(minLength: 4)
            if lastError != nil && isOn {
                Button("Stop retrying") { tunnelManager.disconnect(tunnel: tunnel) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            } else {
                Toggle(tunnel.name, isOn: Binding(
                    get: { isOn },
                    set: { _ in tunnelManager.toggle(tunnel: tunnel) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .help(lastError ?? tunnel.listeningPortsSummary)
    }
}

struct TunnelSubtitle: View {
    let tunnel: Tunnel
    @Environment(TunnelManager.self) private var tunnelManager

    var body: some View {
        let error = tunnelManager.failureSummary(for: tunnel)
        HStack(spacing: 4) {
            if let error {
                Text(error).lineLimit(1)
            } else {
                Text(tunnelManager.status(for: tunnel).title)
                Text(verbatim: "· " + tunnel.listeningPortsSummary).lineLimit(1)
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(error == nil ? Color.secondary : .red)
    }
}

@MainActor
struct GroupHeaderRow: View {
    let title: String
    let tunnels: [Tunnel]
    @Environment(TunnelManager.self) private var tunnelManager

    private var isOn: Bool {
        tunnelManager.isGroupActive(tunnels)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title.isEmpty ? String(localized: "Ungrouped") : title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(isOn ? "Disconnect All" : "Connect All") {
                tunnelManager.toggleGroup(tunnels)
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.medium))
            .help("Toggle all tunnels in this group")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

#Preview {
    MenuBarView()
        .environment(TunnelManager())
}

/// MenuBarExtra uses a template image, so animate its pixels, not the menu window.
@MainActor @Observable
final class MenuPlaneAnimation {
    struct State: Equatable {
        let pending: Set<UUID>
        let failed: Set<UUID>
        let reduceMotion: Bool
    }

    private static let plane = NSImage(resource: .menuPlane)
    private(set) var image = MenuPlaneAnimation.plane
    private var animation: Task<Void, Never>?

    func update(from old: State, to state: State) {
        animation?.cancel()
        image = Self.plane
        let shake = !state.failed.isSubset(of: old.failed)
        guard !state.reduceMotion, shake || !state.pending.isEmpty else { return }

        animation = Task {
            if shake {
                for step in 1...16 {
                    guard !Task.isCancelled else { return }
                    image = Self.frame(offset: 1.8 * sin(CGFloat(step) * .pi / 4))
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
            guard !Task.isCancelled else { return }
            image = Self.plane
            guard !state.pending.isEmpty else { return }
            // Bound the animation even if the connection probe times out.
            for step in 0..<600 {
                guard !Task.isCancelled else { return }
                let cycle = CGFloat(step % 22) / 22
                let brightness = 0.72 + 0.28 * cos(cycle * 2 * .pi)
                image = Self.frame(phase: cycle * 15, opacity: brightness)
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled { image = Self.plane }
        }
    }

    private static func frame(offset: CGFloat = 0, phase: CGFloat? = nil, opacity: CGFloat = 1) -> NSImage {
        let source = plane
        let result = NSImage(size: source.size, flipped: true) { bounds in
            source.draw(in: bounds.offsetBy(dx: offset, dy: 0), from: .zero,
                        operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
            guard let phase, let context = NSGraphicsContext.current?.cgContext else { return true }
            // Follow MenuPlane.svg's orbit, cutting moving gaps out of the template.
            context.translateBy(x: 12.4, y: 7.55)
            context.scaleBy(x: 0.855, y: 0.855)
            context.rotate(by: -.pi / 5)
            context.setBlendMode(.destinationOut)
            context.setLineWidth(2.3)
            context.setLineDash(phase: -phase, lengths: [7, 8])
            context.move(to: CGPoint(x: -4.4, y: -6.2))
            context.addCurve(to: .init(x: 2.3, y: 0), control1: .init(x: -2.9, y: -11.8), control2: .init(x: 2.3, y: -10))
            context.addCurve(to: .init(x: -4.4, y: 6.2), control1: .init(x: 2.3, y: 10), control2: .init(x: -2.9, y: 11.8))
            context.strokePath()
            return true
        }
        result.isTemplate = true
        return result
    }
}
