import Foundation

/// Numeric public CGDisplayMode fields. No names and no pixel buffers.
public struct TopologyDisplayMode: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var ioFlags: UInt32
    public var ioDisplayModeID: Int32

    public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int,
                refreshRate: Double, ioFlags: UInt32, ioDisplayModeID: Int32) {
        self.width = width; self.height = height
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate; self.ioFlags = ioFlags
        self.ioDisplayModeID = ioDisplayModeID
    }
}

/// One public display-topology observation.
/// `uuid` is a display UUID, not a Space id. Names, titles, URLs, window IDs, and images are not representable.
public struct TopologyEvent: Codable, Equatable, Sendable {
    public var monotonicTime: Double
    public var sequence: UInt64
    public var epoch: UInt64
    public var reconfigurationFlags: UInt32?
    public var uuid: String?
    public var runtimeDisplayID: UInt32?
    public var vendor: UInt32?
    public var model: UInt32?
    public var serial: UInt32?
    public var builtIn: Bool?
    public var mirror: Bool?
    public var frame: Frame?
    public var visibleFrame: Frame?
    public var primary: Bool?
    public var mode: TopologyDisplayMode?
    public var rotation: Double?
    public var scale: Double?
    public var workspaceNotification: String?
    public var sampledMonotonicTime: Double?
    public var droppedEventsBefore: UInt64?
    public var workspaceNotificationTime: Double?

    public init(monotonicTime: Double, sequence: UInt64, epoch: UInt64,
                reconfigurationFlags: UInt32? = nil, uuid: String? = nil,
                runtimeDisplayID: UInt32? = nil, vendor: UInt32? = nil, model: UInt32? = nil,
                serial: UInt32? = nil, builtIn: Bool? = nil, mirror: Bool? = nil,
                frame: Frame? = nil, visibleFrame: Frame? = nil, primary: Bool? = nil,
                mode: TopologyDisplayMode? = nil, rotation: Double? = nil, scale: Double? = nil,
                workspaceNotification: String? = nil, workspaceNotificationTime: Double? = nil,
                sampledMonotonicTime: Double? = nil, droppedEventsBefore: UInt64? = nil) {
        self.monotonicTime = monotonicTime; self.sequence = sequence; self.epoch = epoch
        self.reconfigurationFlags = reconfigurationFlags; self.uuid = uuid
        self.runtimeDisplayID = runtimeDisplayID; self.vendor = vendor; self.model = model
        self.serial = serial; self.builtIn = builtIn; self.mirror = mirror
        self.frame = frame; self.visibleFrame = visibleFrame; self.primary = primary
        self.mode = mode; self.rotation = rotation; self.scale = scale
        self.workspaceNotification = workspaceNotification
        self.sampledMonotonicTime = sampledMonotonicTime
        self.droppedEventsBefore = droppedEventsBefore
        self.workspaceNotificationTime = workspaceNotificationTime
    }
}
