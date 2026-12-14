import Foundation

// Run from the repository root:
// swiftc SSHTunnelManager/SSHTunnelManager/Models/Tunnel.swift \
//   SSHTunnelManager/Tests/TunnelEditingTests.swift -o /tmp/tunnel-editing-tests
// /tmp/tunnel-editing-tests
@main
struct TunnelEditingTests {
    static func main() throws {
        for port in [5432, 6379, 8080] {
            let mapping = PortMapping(localPort: port)
            precondition(mapping.localAddress == "127.0.0.1:\(port)")
            precondition(mapping.listener == mapping.localAddress)
        }
        let wildcard = PortMapping(localHost: "0.0.0.0", localPort: 5432)
        precondition(wildcard.listener == "0.0.0.0:5432" && wildcard.localAddress == "127.0.0.1:5432")
        let reverse = PortMapping(forward: .remote, localPort: 5432, remoteHost: "server", remotePort: 15432)
        precondition(reverse.listener == "server:15432")
        precondition(PortMapping(forward: .dynamic, localPort: 1080).listener == "127.0.0.1:1080")

        let original = Tunnel(name: "Demo", host: "demo", useAlias: true)
        var draft = original
        draft.appendMapping(avoiding: [Tunnel(portMappings: [PortMapping(localPort: 8081)])])
        precondition(original.locallyBoundPorts == [8080])
        precondition(draft.locallyBoundPorts == [8080, 8082])
        precondition(!draft.hasSameConnection(as: original))
        draft = original
        draft.name = "Renamed"
        draft.autoConnect.toggle()
        draft.muteNotifications = true
        let mutedData = try JSONEncoder().encode(draft)
        let muted = try JSONDecoder().decode(Tunnel.self, from: mutedData)
        precondition(muted.muteNotifications)
        precondition(draft.hasSameConnection(as: original))

        draft.portMappings.append(PortMapping(forward: .dynamic))
        precondition(draft.mappingError != nil)
        draft.portMappings[1].forward = .remote
        precondition(draft.mappingError == nil && draft.locallyBoundPorts == [8080])
        draft.portMappings.append(PortMapping(forward: .remote, localPort: 9000))
        precondition(draft.mappingError != nil)
        draft.portMappings = [PortMapping(forward: .dynamic, localPort: 65535, remoteHost: "", remotePort: 0)]
        precondition(draft.mappingError == nil)
        draft.appendMapping(avoiding: [])
        precondition(draft.mappingError == nil && draft.portMappings.count == 2)
        for port in [0, -1, 65536] {
            draft.portMappings[0].localPort = port
            precondition(draft.mappingError != nil)
        }

        let reverseProxy = PortMapping(forward: .reverseDynamic, localHost: "", localPort: 0,
                                       remoteHost: "127.0.0.1", remotePort: 17883)
        let localProxy = PortMapping(forward: .dynamic, localPort: 17883)
        var both = Tunnel(portMappings: [localProxy, reverseProxy])
        precondition(both.mappingError == nil && both.locallyBoundPorts == [17883])
        precondition(both.portMappings.flatMap(\.forwardArguments) == [
            "-D", "127.0.0.1:17883", "-R", "127.0.0.1:17883"
        ])
        precondition(reverse.forwardArguments == ["-R", "server:15432:127.0.0.1:5432"])
        precondition(wildcard.forwardArguments == ["-L", "0.0.0.0:5432:127.0.0.1:8080"])
        let roundTrip = try JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(both))
        precondition(roundTrip == both)
        both.portMappings.append(PortMapping(forward: .remote, remotePort: 17883))
        precondition(both.mappingError != nil)
        both.portMappings = [reverseProxy]
        precondition(both.locallyBoundPorts.isEmpty && both.mappingError == nil)
        for option in ["-R17883", "-R 127.0.0.1:17883", "-R 17883:localhost:8080"] {
            both.extraOptions = option
            precondition(both.mappingError != nil)
        }
        both.extraOptions = nil
        for port in [0, 65536] {
            both.portMappings[0].remotePort = port
            precondition(both.mappingError != nil)
        }
        let oldConfig = """
        {"id":"\(original.id)","name":"Demo","host":"demo","port":22,"autoConnect":false,
         "portMappings":[{"id":"\(reverse.id)","forward":"remote","localHost":"127.0.0.1",
         "localPort":5432,"remoteHost":"server","remotePort":15432}],
         "extraOptions":"-R 127.0.0.1:1080 -v -R18080:localhost:8080"}
        """
        let oldTunnel = try JSONDecoder().decode(Tunnel.self, from: Data(oldConfig.utf8))
        precondition(oldTunnel.portMappings == [reverse])
        precondition(oldTunnel.extraReverseForwards == ["127.0.0.1:1080", "18080:localhost:8080"])
        let saved = try JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(oldTunnel))
        precondition(saved == oldTunnel)

        precondition(oldTunnel.expandedReverseProxy == oldTunnel)
        let legacyProxy = Tunnel(portMappings: [localProxy], extraOptions: "-R 127.0.0.1:11082")
        var editor = legacyProxy.expandedReverseProxy
        precondition(editor.portMappings.count == 2 && editor.extraOptions == nil)
        precondition(editor.portMappings.last?.forward == .reverseDynamic)
        precondition(editor.portMappings.flatMap(\.forwardArguments) == ["-D", "127.0.0.1:17883", "-R", "127.0.0.1:11082"])
        precondition(editor.expandedReverseProxy == editor && editor.mappingError == nil)
        precondition(editor.preservingReverseOption(from: legacyProxy) == legacyProxy)
        editor.portMappings[1].remotePort = 11083
        let changed = editor.preservingReverseOption(from: legacyProxy)
        precondition(changed.extraOptions == nil && changed.portMappings[1].remotePort == 11083)
        editor.portMappings.removeLast()
        precondition(editor.preservingReverseOption(from: legacyProxy).extraOptions == nil)
        precondition(Tunnel(extraOptions: "-R 127.0.0.1:9020:localhost:80").expandedReverseProxy.portMappings.count == 1)

        let first = GroupDivider(title: "First")
        let second = GroupDivider(title: "Second")
        var items: [SidebarItem] = [.divider(first), .divider(second)]
        items.insertTunnel(original, in: first.id)
        let ungrouped = Tunnel()
        items.insertTunnel(ungrouped, in: nil)
        precondition(items.map(\.id) == [ungrouped.id, first.id, original.id, second.id])
        precondition(items.groupID(containing: original.id) == first.id)
        precondition(items.groupID(containing: ungrouped.id) == nil)
        let encoded = try JSONEncoder().encode(items)
        let decoded = try JSONDecoder().decode([SidebarItem].self, from: encoded)
        precondition(decoded == items)

        let legacy = """
        {"id":"\(original.id)","name":"Demo","host":"demo","port":22,"autoConnect":false,
         "localHost":"127.0.0.1","localPort":8080,"remoteHost":"app.internal","remotePort":80}
        """
        let migrated = try JSONDecoder().decode(Tunnel.self, from: Data(legacy.utf8))
        precondition(!migrated.muteNotifications)
        precondition(migrated.locallyBoundPorts == [8080])
        precondition(migrated.portMappings.first?.remotePort == 80 && !migrated.useAlias)
        print("Tunnel editing, grouping and configuration compatibility checks passed.")
    }
}
