import Foundation

/// Physical address of a sector: track (cylinder), side and the sector
/// number as recorded in the sector's ID field.
public struct SectorAddress: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var cylinder: Int
    public var head: Int
    public var sector: Int

    public init(cylinder: Int, head: Int, sector: Int) {
        self.cylinder = cylinder
        self.head = head
        self.sector = sector
    }

    public static func < (a: SectorAddress, b: SectorAddress) -> Bool {
        (a.cylinder, a.head, a.sector) < (b.cylinder, b.head, b.sector)
    }

    public var description: String { "\(cylinder)/\(head)/\(sector)" }
}

public enum DiskImageError: Error, LocalizedError, Equatable {
    case unrecognizedFormat
    case truncated
    case noSuchSector(SectorAddress)
    case sizeMismatch
    case writeProtected

    public var errorDescription: String? {
        switch self {
        case .unrecognizedFormat: "This is not a DMK or JV3 disk image."
        case .truncated: "The disk image is truncated."
        case .noSuchSector(let a): "Sector \(a) does not exist on this disk."
        case .sizeMismatch: "Sector data has the wrong size."
        case .writeProtected: "The disk image is write protected."
        }
    }
}

/// A virtual floppy in one of the supported container formats.
public enum DiskImage: Sendable {
    case dmk(DMKImage)
    case jv3(JV3Image)

    public init(data: Data) throws {
        let bytes = [UInt8](data)
        if DMKImage.looksLikeDMK(bytes) {
            self = .dmk(try DMKImage(bytes: bytes))
        } else if JV3Image.looksLikeJV3(bytes) {
            self = .jv3(try JV3Image(bytes: bytes))
        } else {
            throw DiskImageError.unrecognizedFormat
        }
    }

    public var data: Data {
        switch self {
        case .dmk(let d): Data(d.bytes)
        case .jv3(let j): Data(j.bytes)
        }
    }

    public var formatName: String {
        switch self {
        case .dmk: "DMK"
        case .jv3: "JV3"
        }
    }

    public var addresses: [SectorAddress] {
        switch self {
        case .dmk(let d): d.addresses
        case .jv3(let j): j.addresses
        }
    }

    public func read(_ a: SectorAddress) -> [UInt8]? {
        switch self {
        case .dmk(let d): d.read(a)
        case .jv3(let j): j.read(a)
        }
    }

    public func isDoubleDensity(_ a: SectorAddress) -> Bool {
        switch self {
        case .dmk(let d): d.isDoubleDensity(a)
        case .jv3(let j): j.isDoubleDensity(a)
        }
    }

    public mutating func write(_ a: SectorAddress, _ data: [UInt8]) throws {
        switch self {
        case .dmk(var d):
            try d.write(a, data)
            self = .dmk(d)
        case .jv3(var j):
            try j.write(a, data)
            self = .jv3(j)
        }
    }
}
