import Foundation

/// A minimal ZIP writer, store-method only.
///
/// Two of this app's export formats are ZIP containers with different rules:
///
/// - **USDZ** must be uncompressed, and every file's *data* must begin on a 64-byte
///   boundary, which is achieved by padding the extra field of the local header.
/// - **`.sh3d`** is an ordinary ZIP that Sweet Home 3D opens with `java.util.zip`, which
///   reads stored entries without complaint.
///
/// Store-only therefore satisfies both, and keeps this to a page of code with no dependency.
/// The penalty is file size, which for a house model is a few megabytes at most.
public struct ZipWriter: Sendable {

    public struct Entry: Sendable {
        public var path: String
        public var data: Data
        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
        public init(path: String, text: String) {
            self.path = path
            self.data = Data(text.utf8)
        }
    }

    /// Align each entry's data to this many bytes. 64 for USDZ, 1 (no alignment) otherwise.
    public var alignment: Int

    public init(alignment: Int = 1) {
        self.alignment = max(alignment, 1)
    }

    public static let usdz = ZipWriter(alignment: 64)
    public static let standard = ZipWriter(alignment: 1)

    public func archive(_ entries: [Entry]) -> Data {
        var output = Data()
        var directory = Data()
        var count = 0

        for entry in entries {
            let nameBytes = Array(entry.path.utf8)
            let localHeaderStart = output.count
            let crc = Self.crc32(entry.data)

            // Work out how much padding the extra field needs so the data lands on a
            // boundary. The local header is 30 bytes plus the name plus the extra field.
            let headerLength = 30 + nameBytes.count
            var extraLength = 0
            if alignment > 1 {
                let dataStart = localHeaderStart + headerLength
                let remainder = dataStart % alignment
                if remainder != 0 {
                    extraLength = alignment - remainder
                    // An extra field needs at least a 4-byte header of its own; if the gap is
                    // too small to hold one, take a whole extra block.
                    if extraLength < 4 { extraLength += alignment }
                }
            }

            // --- Local file header ---
            output.append(uint32: 0x0403_4b50)       // signature
            output.append(uint16: 20)                // version needed
            output.append(uint16: 0)                 // flags
            output.append(uint16: 0)                 // method: store
            output.append(uint16: 0)                 // mod time
            output.append(uint16: 0x21)              // mod date (1 Jan 1996), fixed for determinism
            output.append(uint32: crc)
            output.append(uint32: UInt32(entry.data.count))
            output.append(uint32: UInt32(entry.data.count))
            output.append(uint16: UInt16(nameBytes.count))
            output.append(uint16: UInt16(extraLength))
            output.append(contentsOf: nameBytes)
            if extraLength > 0 {
                // A 0xFFFF extra block is ignored by readers, which is what USDZ expects.
                output.append(uint16: 0xFFFF)
                output.append(uint16: UInt16(extraLength - 4))
                output.append(Data(repeating: 0, count: extraLength - 4))
            }

            let dataOffset = output.count
            if alignment > 1 {
                precondition(dataOffset % alignment == 0, "entry data must be aligned")
            }
            output.append(entry.data)

            // --- Central directory record ---
            directory.append(uint32: 0x0201_4b50)
            directory.append(uint16: 20)             // version made by
            directory.append(uint16: 20)             // version needed
            directory.append(uint16: 0)
            directory.append(uint16: 0)              // store
            directory.append(uint16: 0)
            directory.append(uint16: 0x21)
            directory.append(uint32: crc)
            directory.append(uint32: UInt32(entry.data.count))
            directory.append(uint32: UInt32(entry.data.count))
            directory.append(uint16: UInt16(nameBytes.count))
            directory.append(uint16: UInt16(extraLength))
            directory.append(uint16: 0)              // comment length
            directory.append(uint16: 0)              // disk number
            directory.append(uint16: 0)              // internal attributes
            directory.append(uint32: 0)              // external attributes
            directory.append(uint32: UInt32(localHeaderStart))
            directory.append(contentsOf: nameBytes)
            if extraLength > 0 {
                directory.append(uint16: 0xFFFF)
                directory.append(uint16: UInt16(extraLength - 4))
                directory.append(Data(repeating: 0, count: extraLength - 4))
            }
            count += 1
        }

        let directoryOffset = output.count
        output.append(directory)

        // --- End of central directory ---
        output.append(uint32: 0x0605_4b50)
        output.append(uint16: 0)                     // this disk
        output.append(uint16: 0)                     // disk with directory
        output.append(uint16: UInt16(count))
        output.append(uint16: UInt16(count))
        output.append(uint32: UInt32(directory.count))
        output.append(uint32: UInt32(directoryOffset))
        output.append(uint16: 0)                     // comment length

        return output
    }

    // MARK: - CRC-32

    static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data {
            c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
        }
        return c ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func append(uint16 value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }
    mutating func append(uint32 value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
