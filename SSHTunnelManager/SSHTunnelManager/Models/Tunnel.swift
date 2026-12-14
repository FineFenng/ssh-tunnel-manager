import Foundation

/// How a port mapping forwards traffic.
enum ForwardType: String, Codable, Hashable, CaseIterable {
    case local      // ssh -L : a fixed local→remote port forward
    case remote     // ssh -R : a fixed remote→local port forward (the remote
                    // host binds the port; traffic arriving there is sent
                    // back to this Mac)
    case dynamic    // ssh -D : a SOCKS proxy (destinations chosen per request)
    case reverseDynamic // ssh -R [bind_address:]port, with no fixed target

    var listensRemotely: Bool { self == .remote || self == .reverseDynamic }
    var isDynamic: Bool { self == .dynamic || self == .reverseDynamic }
}

struct PortMapping: Identifiable, Codable, Hashable {
    var id: UUID
    var forward: ForwardType
    var localHost: String
    var localPort: Int
    var remoteHost: String
    var remotePort: Int

    init(
        id: UUID = UUID(),
        forward: ForwardType = .local,
        localHost: String = "127.0.0.1",
        localPort: Int = 8080,
        remoteHost: String = "127.0.0.1",
        remotePort: Int = 8080
    ) {
        self.id = id
        self.forward = forward
        self.localHost = localHost
        self.localPort = localPort
        self.remoteHost = remoteHost
        self.remotePort = remotePort
    }

    var listener: String {
        forward.listensRemotely ? "\(remoteHost):\(remotePort)" : "\(localHost):\(localPort)"
    }

    var forwardArguments: [String] {
        switch forward {
        case .local: ["-L", "\(listener):\(remoteHost):\(remotePort)"]
        case .remote: ["-R", "\(listener):\(localHost):\(localPort)"]
        case .dynamic: ["-D", listener]
        case .reverseDynamic: ["-R", listener]
        }
    }

    // A wildcard listener is reachable on loopback on the listening machine.
    var proxyAddress: String {
        forward.listensRemotely ? Self.loopbackAddress(remoteHost, remotePort) : localAddress
    }

    var localAddress: String { Self.loopbackAddress(localHost, localPort) }

    private static func loopbackAddress(_ host: String, _ port: Int) -> String {
        switch host {
        case "*", "0.0.0.0": "127.0.0.1:\(port)"
        case "::", "[::]": "[::1]:\(port)"
        default: "\(host):\(port)"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, forward, localHost, localPort, remoteHost, remotePort
    }

    // Custom decoder so older configs without `forward` default to .local.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        forward = try c.decodeIfPresent(ForwardType.self, forKey: .forward) ?? .local
        localHost = try c.decode(String.self, forKey: .localHost)
        localPort = try c.decode(Int.self, forKey: .localPort)
        remoteHost = try c.decode(String.self, forKey: .remoteHost)
        remotePort = try c.decode(Int.self, forKey: .remotePort)
    }
}

struct Tunnel: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var host: String           // user@server.com or SSH config alias
    var port: Int              // SSH port (default 22)
    var portMappings: [PortMapping]
    var identityFile: String?  // Path to identity file (~/.ssh/id_rsa)
    var muteNotifications = false
    var autoConnect: Bool      // Connect on app launch
    var useAlias: Bool         // Use host as SSH config alias (no -i, no -p unless non-22)

    // Connection hardening options. nil means "use the app's default",
    // so existing configs without these keys behave exactly as before.
    var connectTimeout: Int?         // -o ConnectTimeout=N (seconds)
    var serverAliveInterval: Int?    // -o ServerAliveInterval=N (seconds)
    var serverAliveCountMax: Int?    // -o ServerAliveCountMax=N

    // Simple on/off connection options. Unlike the Int? options above these
    // have an unambiguous "off" state, so a plain Bool (defaulting to false)
    // is enough — no separate "use app default" case to represent.
    var compression: Bool          // -C (compress the data stream)
    var disableTCPKeepAlive: Bool  // -o TCPKeepAlive=no — keep the tunnel up through brief
                                   // outages; rely on the ServerAlive probes above instead of
                                   // TCP-level dead-path teardown. (ssh defaults to yes.)
    var skipHostKeyCheck: Bool     // -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null —
                                   // insecure: skips host-key verification, for hosts recreated
                                   // on the same address.

    // -J host[:port][,host2[:port2]...] — hop through one or more
    // intermediate hosts to reach `host`, replacing a manual multi-hop ssh.
    // nil/empty means "connect directly", matching today's behavior.
    var proxyJump: String?

    // Extra ssh arguments appended verbatim (split on whitespace), e.g.
    // "-o ConnectTimeout=5 -v". A power-user escape hatch for flags the UI
    // doesn't expose. nil/empty adds nothing, matching today's behavior.
    var extraOptions: String?

    // Command ssh runs on this Mac right after the tunnel connects, passed as
    // -o PermitLocalCommand=yes -o LocalCommand=<value>. ssh executes it via
    // the user's shell on every (re)connect, since each reconnect spawns a
    // fresh ssh. nil/empty adds nothing.
    var localCommand: String?

    // Replacement for /usr/bin/ssh, e.g. "/opt/homebrew/bin/tsh ssh" for
    // Teleport. First token is the executable, the rest lead the arguments.
    // When set, only -N, the port forwards, extraOptions, and the host are
    // passed — identity/port/compression and the app's OpenSSH -o hardening
    // flags are skipped, since a non-OpenSSH client may reject them (tsh
    // hard-errors on RemoteCommand=none). nil/empty uses /usr/bin/ssh.
    var customCommand: String?

    // Path to an existing ControlMaster socket, passed as -o ControlPath=<value>
    // instead of the hardened ControlPath=none. Lets the tunnel piggyback on a
    // connection the user authenticated in a terminal (interactive password,
    // TOTP/Duo 2FA — issue #18): the master answers the prompts once, this
    // forward attaches without any. The app still never becomes a master
    // (ControlMaster=no) and stays non-interactive (BatchMode=yes) — with no
    // live master, the connect fails visibly instead of hanging on a prompt.
    // nil/empty keeps ControlPath=none.
    var controlPath: String?

    /// Fallback used when a tunnel doesn't override `serverAliveInterval`.
    static let defaultServerAliveInterval = 30
    /// Fallback used when a tunnel doesn't override `serverAliveCountMax`.
    static let defaultServerAliveCountMax = 3

    init(
        id: UUID = UUID(),
        name: String = "",
        host: String = "",
        port: Int = 22,
        portMappings: [PortMapping] = [PortMapping()],
        identityFile: String? = nil,
        autoConnect: Bool = false,
        useAlias: Bool = false,
        connectTimeout: Int? = nil,
        serverAliveInterval: Int? = nil,
        serverAliveCountMax: Int? = nil,
        compression: Bool = false,
        disableTCPKeepAlive: Bool = false,
        skipHostKeyCheck: Bool = false,
        proxyJump: String? = nil,
        extraOptions: String? = nil,
        localCommand: String? = nil,
        customCommand: String? = nil,
        controlPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.portMappings = portMappings.isEmpty ? [PortMapping()] : portMappings
        self.identityFile = identityFile
        self.autoConnect = autoConnect
        self.useAlias = useAlias
        self.connectTimeout = connectTimeout
        self.serverAliveInterval = serverAliveInterval
        self.serverAliveCountMax = serverAliveCountMax
        self.compression = compression
        self.disableTCPKeepAlive = disableTCPKeepAlive
        self.skipHostKeyCheck = skipHostKeyCheck
        self.proxyJump = proxyJump
        self.extraOptions = extraOptions
        self.localCommand = localCommand
        self.customCommand = customCommand
        self.controlPath = controlPath
    }

    /// True when `other` would produce the same `ssh` invocation as `self`.
    /// Name and autoConnect are ignored — changing them needs no reconnect.
    func hasSameConnection(as other: Tunnel) -> Bool {
        host == other.host &&
        port == other.port &&
        portMappings == other.portMappings &&
        identityFile == other.identityFile &&
        useAlias == other.useAlias &&
        connectTimeout == other.connectTimeout &&
        serverAliveInterval == other.serverAliveInterval &&
        serverAliveCountMax == other.serverAliveCountMax &&
        compression == other.compression &&
        disableTCPKeepAlive == other.disableTCPKeepAlive &&
        skipHostKeyCheck == other.skipHostKeyCheck &&
        proxyJump == other.proxyJump &&
        extraOptions == other.extraOptions &&
        localCommand == other.localCommand &&
        customCommand == other.customCommand &&
        controlPath == other.controlPath
    }

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, portMappings, identityFile, autoConnect, useAlias, muteNotifications
        case connectTimeout, serverAliveInterval, serverAliveCountMax
        case compression, disableTCPKeepAlive, skipHostKeyCheck, proxyJump, extraOptions
        case localCommand
        case customCommand
        case controlPath
        // Legacy single-mapping fields
        case localHost, localPort, remoteHost, remotePort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        identityFile = try container.decodeIfPresent(String.self, forKey: .identityFile)
        muteNotifications = try container.decodeIfPresent(Bool.self, forKey: .muteNotifications) ?? false
        autoConnect = try container.decode(Bool.self, forKey: .autoConnect)
        useAlias = try container.decodeIfPresent(Bool.self, forKey: .useAlias) ?? false
        // Absent in older configs — nil keeps the previous hardcoded behavior.
        connectTimeout = try container.decodeIfPresent(Int.self, forKey: .connectTimeout)
        serverAliveInterval = try container.decodeIfPresent(Int.self, forKey: .serverAliveInterval)
        serverAliveCountMax = try container.decodeIfPresent(Int.self, forKey: .serverAliveCountMax)
        // Absent in older configs — false matches today's behavior (neither
        // flag is currently passed to ssh at all).
        compression = try container.decodeIfPresent(Bool.self, forKey: .compression) ?? false
        disableTCPKeepAlive = try container.decodeIfPresent(Bool.self, forKey: .disableTCPKeepAlive) ?? false
        skipHostKeyCheck = try container.decodeIfPresent(Bool.self, forKey: .skipHostKeyCheck) ?? false
        // Absent in older configs — nil means "connect directly", i.e. no -J.
        proxyJump = try container.decodeIfPresent(String.self, forKey: .proxyJump)
        // Absent in older configs — nil adds no extra arguments.
        extraOptions = try container.decodeIfPresent(String.self, forKey: .extraOptions)
        // Absent in older configs — nil runs no command.
        localCommand = try container.decodeIfPresent(String.self, forKey: .localCommand)
        // Absent in older configs — nil keeps /usr/bin/ssh.
        customCommand = try container.decodeIfPresent(String.self, forKey: .customCommand)
        // Absent in older configs — nil keeps ControlPath=none.
        controlPath = try container.decodeIfPresent(String.self, forKey: .controlPath)

        if let mappings = try container.decodeIfPresent([PortMapping].self, forKey: .portMappings),
           !mappings.isEmpty {
            portMappings = mappings
        } else {
            // Migrate old configs with a single port mapping
            let localHost = try container.decode(String.self, forKey: .localHost)
            let localPort = try container.decode(Int.self, forKey: .localPort)
            let remoteHost = try container.decode(String.self, forKey: .remoteHost)
            let remotePort = try container.decode(Int.self, forKey: .remotePort)
            portMappings = [PortMapping(
                localHost: localHost,
                localPort: localPort,
                remoteHost: remoteHost,
                remotePort: remotePort
            )]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(portMappings, forKey: .portMappings)
        try container.encodeIfPresent(identityFile, forKey: .identityFile)
        if muteNotifications { try container.encode(true, forKey: .muteNotifications) }
        try container.encode(autoConnect, forKey: .autoConnect)
        try container.encode(useAlias, forKey: .useAlias)
        try container.encodeIfPresent(connectTimeout, forKey: .connectTimeout)
        try container.encodeIfPresent(serverAliveInterval, forKey: .serverAliveInterval)
        try container.encodeIfPresent(serverAliveCountMax, forKey: .serverAliveCountMax)
        try container.encode(compression, forKey: .compression)
        try container.encode(disableTCPKeepAlive, forKey: .disableTCPKeepAlive)
        try container.encode(skipHostKeyCheck, forKey: .skipHostKeyCheck)
        try container.encodeIfPresent(proxyJump, forKey: .proxyJump)
        try container.encodeIfPresent(extraOptions, forKey: .extraOptions)
        try container.encodeIfPresent(localCommand, forKey: .localCommand)
        try container.encodeIfPresent(customCommand, forKey: .customCommand)
        try container.encodeIfPresent(controlPath, forKey: .controlPath)
    }

    /// Show existing -R options without changing their order or adding them twice.
    var extraReverseForwards: [String] {
        var tokens = (extraOptions ?? "").split(whereSeparator: \.isWhitespace).makeIterator()
        var forwards: [String] = []
        while let token = tokens.next() {
            if token == "-R", let value = tokens.next() {
                forwards.append(String(value))
            } else if token.hasPrefix("-R"), token.count > 2 {
                forwards.append(String(token.dropFirst(2)))
            }
        }
        return forwards
    }

    // The old editor stored reverse SOCKS as a standalone -R option.
    // Only expand an unambiguous TCP listener. Keep mixed options, socket
    // paths and custom client arguments intact, in their original order.
    var expandedReverseProxy: Tunnel {
        guard let extraOptions, customCommand?.isEmpty != false else { return self }
        let tokens = extraOptions.split(whereSeparator: \.isWhitespace)
        let value: Substring
        if tokens.count == 2, tokens[0] == "-R" {
            value = tokens[1]
        } else if tokens.count == 1, tokens[0].hasPrefix("-R") {
            value = tokens[0].dropFirst(2)
        } else {
            return self
        }
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, !fields[0].isEmpty, !fields[0].contains("/"),
              let port = Int(fields[1]), (1...65535).contains(port),
              !portMappings.contains(where: { $0.id == id }) else { return self }
        var draft = self
        // Stable across view updates, without allocating a new ID on each read.
        draft.portMappings.append(PortMapping(id: id, forward: .reverseDynamic,
                                              remoteHost: String(fields[0]), remotePort: port))
        draft.extraOptions = nil
        return draft
    }

    // Opening the editor or changing an unrelated setting must not migrate
    // the stored flag, or cause a reconnect just because it was displayed.
    func preservingReverseOption(from source: Tunnel) -> Tunnel {
        let expanded = source.expandedReverseProxy
        guard expanded.portMappings.count > source.portMappings.count,
              let proxy = expanded.portMappings.last,
              let index = portMappings.firstIndex(of: proxy),
              portMappings.count > 1, extraOptions == nil else { return self }
        var saved = self
        saved.portMappings.remove(at: index)
        saved.extraOptions = source.extraOptions
        return saved
    }

    var mappingsSummary: String {
        expandedReverseProxy.portMappings.map { m in
            switch m.forward {
            case .reverseDynamic: return "R SOCKS :\(m.remotePort)"
            case .dynamic: return "SOCKS :\(m.localPort)"
            case .remote: return "R :\(m.remotePort) → :\(m.localPort)"
            case .local: return ":\(m.localPort) → :\(m.remotePort)"
            }
        }.joined(separator: ", ")
    }

    mutating func appendMapping(avoiding tunnels: [Tunnel]) {
        let highest = locallyBoundPorts.filter { (1...65535).contains($0) }.max() ?? 8079
        portMappings.append(Self.availableMapping(startingAt: highest + 1, avoiding: tunnels + [self]))
    }

    static func availableMapping(startingAt start: Int = 8080, avoiding tunnels: [Tunnel]) -> PortMapping {
        let used = Set(tunnels.flatMap(\.locallyBoundPorts))
        let port = (min(start, 65536)..<65536).first { !used.contains($0) }
            ?? (1024...65535).first { !used.contains($0) } ?? 8080
        return PortMapping(localPort: port, remotePort: port)
    }

    var mappingError: String? {
        func valid(_ host: String, _ port: Int) -> Bool {
            !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...65535).contains(port)
        }
        var local = Set<String>()
        // Recognize explicit TCP listeners in existing -R options. Leave
        // socket paths and other forms untouched for the SSH client.
        var remote = Set(extraReverseForwards.compactMap { value -> String? in
            var parts = value.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 1 || parts.count == 3 { parts.insert("127.0.0.1", at: 0) }
            guard parts.count == 2 || parts.count == 4, let port = Int(parts[1]) else { return nil }
            return "\(parts[0].lowercased()):\(port)"
        })
        for mapping in portMappings {
            guard mapping.forward == .reverseDynamic || valid(mapping.localHost, mapping.localPort),
                  mapping.forward == .dynamic || valid(mapping.remoteHost, mapping.remotePort) else {
                return String(localized: "Enter a host and a port from 1 to 65535.")
            }
            let unique = mapping.forward.listensRemotely
                ? remote.insert("\(mapping.remoteHost.lowercased()):\(mapping.remotePort)").inserted
                : local.insert("\(mapping.localHost.lowercased()):\(mapping.localPort)").inserted
            if !unique { return String(localized: "Duplicate listening address in this tunnel.") }
        }
        return nil
    }

    var listeningPortsSummary: String {
        expandedReverseProxy.portMappings.map { mapping in
            switch mapping.forward {
            case .local: return String(mapping.localPort)
            case .reverseDynamic: return String(localized: "Reverse SOCKS \(String(mapping.remotePort))")
            case .remote: return String(localized: "Remote \(String(mapping.remotePort))")
            case .dynamic: return "SOCKS \(mapping.localPort)"
            }
        }.joined(separator: ", ")
    }

    /// Ports this tunnel binds on *this* Mac. Local forwards (-L) and SOCKS
    /// proxies (-D) listen locally; a remote forward (-R) binds on the server,
    /// so its `localPort` is a remote port and must be excluded from any
    /// local-port check (conflict detection, the "already in use" pre-flight,
    /// the establish probe).
    var locallyBoundPorts: [Int] {
        portMappings.filter { !$0.forward.listensRemotely }.map(\.localPort)
    }
}


/// A standalone divider that begins a group; carries an optional name and is
/// reordered independently of tunnels.
struct GroupDivider: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String

    init(id: UUID = UUID(), title: String = "") {
        self.id = id
        self.title = title
    }
}

/// One entry in the sidebar/menu ordering: a tunnel or a group divider.
enum SidebarItem: Identifiable, Hashable {
    case tunnel(Tunnel)
    case divider(GroupDivider)

    var id: UUID {
        switch self {
        case .tunnel(let t): return t.id
        case .divider(let d): return d.id
        }
    }

    var tunnel: Tunnel? {
        if case .tunnel(let t) = self { return t }
        return nil
    }

    var divider: GroupDivider? {
        if case .divider(let d) = self { return d }
        return nil
    }
}

extension SidebarItem: Codable {
    private enum Kind: String, Codable { case tunnel, divider }
    private enum CodingKeys: String, CodingKey { case kind, tunnel, divider }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .tunnel: self = .tunnel(try c.decode(Tunnel.self, forKey: .tunnel))
        case .divider: self = .divider(try c.decode(GroupDivider.self, forKey: .divider))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .tunnel(let t):
            try c.encode(Kind.tunnel, forKey: .kind)
            try c.encode(t, forKey: .tunnel)
        case .divider(let d):
            try c.encode(Kind.divider, forKey: .kind)
            try c.encode(d, forKey: .divider)
        }
    }
}

/// A contiguous run of tunnels between dividers.
/// `title` is nil for the leading run before the first divider.
struct TunnelGroup: Identifiable {
    let id: String
    let title: String?
    let tunnels: [Tunnel]
}

extension Array where Element == SidebarItem {
    /// All tunnels in order, ignoring dividers.
    var tunnels: [Tunnel] { compactMap(\.tunnel) }

    /// Split into groups: each divider begins a new group with its title;
    /// tunnels before the first divider form a leading group with a nil title.
    func grouped() -> [TunnelGroup] {
        var groups: [TunnelGroup] = []
        var currentTunnels: [Tunnel] = []
        var currentTitle: String?

        func flush() {
            guard let first = currentTunnels.first else { return }
            groups.append(TunnelGroup(id: first.id.uuidString, title: currentTitle, tunnels: currentTunnels))
        }

        for item in self {
            switch item {
            case .tunnel(let t):
                currentTunnels.append(t)
            case .divider(let d):
                flush()
                currentTunnels = []
                currentTitle = d.title
            }
        }
        flush()
        return groups
    }
}

extension Array where Element == SidebarItem {
    func groupID(containing itemID: UUID?) -> UUID? {
        guard let itemID else { return nil }
        return prefix { $0.id != itemID }.compactMap(\.divider).last?.id
    }

    /// A group ends at the next divider, including when it has no tunnels.
    mutating func insertTunnel(_ tunnel: Tunnel, in groupID: UUID?) {
        let start = groupID.flatMap { id in firstIndex { $0.divider?.id == id } }.map { $0 + 1 } ?? 0
        let end = self[start...].firstIndex { $0.divider != nil } ?? endIndex
        insert(.tunnel(tunnel), at: end)
    }
}
