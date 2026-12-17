import CoreGraphics
import Darwin
import Foundation
import HarborCore

/// Public, numeric metadata only. Invoked by the existing serial AX observation;
/// no file IO, private symbols, Screen Recording request, names, titles or images.
enum SystemWindowMetadata {
    /// One system listing: the correlatable layer-zero records (nil when malformed) and every
    /// window number in it, whatever its layer or size.
    struct Snapshot {
        var records: [SystemWindowRecord]?
        var windowIDs: Set<UInt32>
        /// Every listed window number with the process that owns it.
        var owners: [UInt32: Int32] = [:]
    }

    static func snapshot() -> Snapshot? {
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        return Snapshot(records: records(from: rows), windowIDs: windowIDs(from: rows), owners: owners(from: rows))
    }

    static func read() -> [SystemWindowRecord]? { snapshot()?.records }

    /// Unfiltered on purpose: this set is used only to say that a number is absent.
    static func windowIDs(from rows: [[String: Any]]) -> Set<UInt32> {
        Set(rows.compactMap { row in
            (row[kCGWindowNumber as String] as? NSNumber).flatMap { UInt32(exactly: $0.int64Value) }
        })
    }

    /// Number -> owner process for every row that has both. Numbers and process ids only.
    static func owners(from rows: [[String: Any]]) -> [UInt32: Int32] {
        var result: [UInt32: Int32] = [:]
        for row in rows {
            guard let number = (row[kCGWindowNumber as String] as? NSNumber).flatMap({ UInt32(exactly: $0.int64Value) }),
                  let pid = (row[kCGWindowOwnerPID as String] as? NSNumber).flatMap({ Int32(exactly: $0.int64Value) })
            else { continue }
            result[number] = pid
        }
        return result
    }

    static func records(from rows: [[String: Any]]) -> [SystemWindowRecord]? {
        var result: [SystemWindowRecord] = []
        for row in rows {
            guard let layer = row[kCGWindowLayer as String] as? NSNumber else { return nil }
            if layer.intValue != 0 { continue }
            guard let pidNumber = row[kCGWindowOwnerPID as String] as? NSNumber,
                  let pid = Int32(exactly: pidNumber.int64Value), pid > 0,
                  let idNumber = row[kCGWindowNumber as String] as? NSNumber,
                  let id = UInt32(exactly: idNumber.int64Value), id > 0,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? NSNumber, let y = bounds["Y"] as? NSNumber,
                  let width = bounds["Width"] as? NSNumber, let height = bounds["Height"] as? NSNumber else { return nil }
            let frame = Frame(x: x.doubleValue, y: y.doubleValue, width: width.doubleValue, height: height.doubleValue)
            guard [frame.x, frame.y, frame.width, frame.height].allSatisfy(\.isFinite),
                  frame.width >= 0, frame.height >= 0 else { return nil }
            // Zero-area system surfaces cannot correspond to a valid standard AX frame.
            if frame.width == 0 || frame.height == 0 { continue }
            result.append(SystemWindowRecord(processID: pid, windowID: id, frame: frame))
        }
        return result
    }

    static func bootSessionID() -> UUID? {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = buffer.count
        let result = buffer.withUnsafeMutableBytes { bytes in
            sysctlbyname("kern.bootsessionuuid", bytes.baseAddress, &count, nil, 0)
        }
        guard result == 0, count > 0, count <= buffer.count, buffer[count - 1] == 0 else { return nil }
        return UUID(uuidString: String(cString: buffer))
    }
}
