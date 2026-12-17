import Testing
import Foundation
@testable import HarborCore

struct TopologyEventTests {
    private static let forbiddenKeys: Set<String> = ["title", "url", "windowName", "screenshot"]
    private static let allowedKeys: Set<String> = [
        "monotonicTime", "sequence", "epoch", "reconfigurationFlags", "uuid",
        "runtimeDisplayID", "vendor", "model", "serial", "builtIn", "mirror",
        "frame", "visibleFrame", "primary", "mode", "rotation", "scale",
        "workspaceNotification", "workspaceNotificationTime", "sampledMonotonicTime", "droppedEventsBefore",
        "x", "y", "width", "height", "pixelWidth", "pixelHeight", "refreshRate",
        "ioFlags", "ioDisplayModeID"
    ]

    @Test func testEncodedEventOmitsPrivateKeys() throws {
        let populated = TopologyEvent(
            monotonicTime: 12.5, sequence: 3, epoch: 1, reconfigurationFlags: 0x11,
            uuid: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE", runtimeDisplayID: 7,
            vendor: 1552, model: 41000, serial: 42, builtIn: true, mirror: false,
            frame: Frame(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: Frame(x: -1920, y: 25, width: 1920, height: 1055),
            primary: false,
            mode: TopologyDisplayMode(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160,
                                      refreshRate: 60, ioFlags: 7, ioDisplayModeID: 4),
            rotation: 90, scale: 2,
            workspaceNotification: "NSWorkspaceActiveSpaceDidChangeNotification",
            workspaceNotificationTime: 12.5, sampledMonotonicTime: 12.6, droppedEventsBefore: 2)
        let sparse = TopologyEvent(monotonicTime: 1, sequence: 1, epoch: 0)
        for event in [populated, sparse] {
            let data = try JSONEncoder().encode(event)
            let keys = jsonKeys(in: try JSONSerialization.jsonObject(with: data))
            #expect(keys.contains("monotonicTime"))
            #expect(Self.forbiddenKeys.isDisjoint(with: keys))
            #expect(keys.isSubset(of: Self.allowedKeys))
            #expect(try JSONDecoder().decode(TopologyEvent.self, from: data) == event)
        }
        let populatedKeys = jsonKeys(in: try JSONSerialization.jsonObject(with: JSONEncoder().encode(populated)))
        #expect(populatedKeys.isSuperset(of: ["monotonicTime", "sequence", "epoch", "uuid", "frame", "mode"]))
    }

    private func jsonKeys(in value: Any) -> Set<String> {
        if let dictionary = value as? [String: Any] {
            return dictionary.reduce(into: []) { keys, item in
                keys.insert(item.key)
                keys.formUnion(jsonKeys(in: item.value))
            }
        }
        if let list = value as? [Any] {
            return list.reduce(into: []) { keys, item in keys.formUnion(jsonKeys(in: item)) }
        }
        return []
    }
}
