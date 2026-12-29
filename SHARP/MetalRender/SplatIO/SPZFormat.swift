import CZstd
import Foundation
import zlib

/// Errors thrown while encoding or decoding `.spz` (Niantic Gaussian Splatting) files.
public enum SPZError: Error, LocalizedError, Equatable, Sendable {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case invalidHeader(String)
    case invalidPointCount(UInt32)
    case unsupportedSHDegree(UInt8)
    case invalidTOC(String)
    case streamCountMismatch(expected: Int, actual: Int)
    case streamSizeMismatch(streamIndex: Int, expected: Int, actual: Int)
    case zstdCompressionFailed(String)
    case zstdDecompressionFailed(String)
    case gzipCompressionFailed(String)
    case gzipDecompressionFailed(String)
    case truncatedData(String)
    case emptyPointCloud
    case invalidQuantizationBits(sh1Bits: UInt8, shRestBits: UInt8)

    public var errorDescription: String? {
        switch self {
        case .invalidMagic:
            return "Invalid SPZ magic bytes (expected 'NGSP' or Gzip header)."
        case let .unsupportedVersion(v):
            return "Unsupported SPZ format version: \(v)."
        case let .invalidHeader(msg):
            return "Invalid SPZ header: \(msg)"
        case let .invalidPointCount(n):
            return "Invalid SPZ point count: \(n)."
        case let .unsupportedSHDegree(d):
            return "Unsupported SPZ spherical harmonics degree: \(d)."
        case let .invalidTOC(msg):
            return "Invalid SPZ v4 table of contents: \(msg)"
        case let .streamCountMismatch(expected, actual):
            return "SPZ stream count mismatch (expected \(expected), got \(actual))."
        case let .streamSizeMismatch(idx, expected, actual):
            return "SPZ stream \(idx) uncompressed size mismatch (expected \(expected), got \(actual))."
        case let .zstdCompressionFailed(msg):
            return "ZSTD compression failed: \(msg)"
        case let .zstdDecompressionFailed(msg):
            return "ZSTD decompression failed: \(msg)"
        case let .gzipCompressionFailed(msg):
            return "Gzip compression failed: \(msg)"
        case let .gzipDecompressionFailed(msg):
            return "Gzip decompression failed: \(msg)"
        case let .truncatedData(msg):
            return "Truncated SPZ data: \(msg)"
        case .emptyPointCloud:
            return "Cannot encode an empty Gaussian point cloud to SPZ."
        case let .invalidQuantizationBits(sh1, shRest):
            return "Invalid SH quantization bits (sh1Bits=\(sh1), shRestBits=\(shRest); expected 1...8)."
        }
    }
}

/// Constants matching `nianticlabs/spz` (`load-spz.h` / `load-spz.cc` / `splat-utils.h`).
public enum SPZConstants {
    /// Little-endian 0x5053474E ("NGSP").
    public static let magic: UInt32 = 0x5053_474E
    public static let gzipMagic0: UInt8 = 0x1F
    public static let gzipMagic1: UInt8 = 0x8B

    public static let latestVersion: UInt32 = 4
    public static let minZstdVersion: UInt32 = 4
    public static let minSmallestThreeVersion: UInt32 = 3

    public static let v4HeaderSize: Int = 32
    public static let legacyHeaderSize: Int = 16
    public static let tocEntrySize: Int = 16 // 2 × UInt64 (compressedSize, uncompressedSize)

    public static let flagAntialiased: UInt8 = 0x01
    public static let flagHasExtensions: UInt8 = 0x02

    /// Adobe coordinate-system extension record type ID (`SPZ_ADOBE_coordinate_system`).
    public static let adobeCoordinateSystemExtensionType: UInt32 = 0xADBE_0003

    public static let shMaxDegree: Int = 4
    public static let colorScale: Float = 0.15
    public static let sqrt1_2: Float = 0.707106781186547524401

    public static let defaultFractionalBits: UInt8 = 12
    public static let defaultSH1Bits: UInt8 = 5
    public static let defaultSHRestBits: UInt8 = 4
    public static let defaultZstdCompressionLevel: Int32 = 12

    /// Upper bound on uncompressed/compressed ratio used to reject zip/zstd-bomb headers.
    public static let maxCompressionRatio: UInt64 = 1024
    /// Minimum bytes per point (positions stream alone: 3 × 3 bytes).
    public static let minBytesPerPoint: UInt64 = 9

    /// Number of higher-order SH coefficients per color channel for degree 0...4.
    @inline(__always)
    public static func dimForDegree(_ degree: Int) -> Int {
        switch degree {
        case 0: return 0
        case 1: return 3
        case 2: return 8
        case 3: return 15
        case 4: return 24
        default: return 0
        }
    }
}

/// Parsed metadata header of an SPZ file (v1–v4).
public struct SPZHeader: Sendable, Equatable {
    public let version: UInt32
    public let numPoints: Int
    public let shDegree: Int
    public let fractionalBits: Int
    public let antialiased: Bool
    public let hasExtensions: Bool
    public let numStreams: Int
    public let tocByteOffset: Int
    /// Storage coordinate system resolved from `SPZ_ADOBE_coordinate_system` if present, otherwise `.rub`.
    public let storageCoordinateSystem: SplatCoordinateSystem

    public var usesFloat16Positions: Bool { version == 1 }
    public var usesQuaternionSmallestThree: Bool { version >= SPZConstants.minSmallestThreeVersion }
}

/// Options controlling SPZ encoding.
public struct SPZEncodeOptions: Sendable, Equatable {
    /// Target SPZ format version (4 = ZSTD multi-stream default; 2 or 3 = legacy Gzip).
    public var version: UInt32
    /// Coordinate system of the input `SplatPoint` array (`.rdf` for SplatStereo / PLY).
    public var sourceCoordinateSystem: SplatCoordinateSystem
    /// Fixed-point fractional precision bits for positions (default 12 ≈ 0.244 mm).
    public var fractionalBits: UInt8
    /// Sets `FlagAntialiased` in header (Mip-Splatting antialiasing).
    public var antialiased: Bool
    /// Quantization bits for SH degree 1 (default 5, range 1...8).
    public var sh1Bits: UInt8
    /// Quantization bits for SH degrees 2+ (default 4, range 1...8).
    public var shRestBits: UInt8
    /// ZSTD compression level for v4 streams (default 12, matching `nianticlabs/spz`).
    public var compressionLevel: Int32

    public init(
        version: UInt32 = SPZConstants.latestVersion,
        sourceCoordinateSystem: SplatCoordinateSystem = .rdf,
        fractionalBits: UInt8 = SPZConstants.defaultFractionalBits,
        antialiased: Bool = false,
        sh1Bits: UInt8 = SPZConstants.defaultSH1Bits,
        shRestBits: UInt8 = SPZConstants.defaultSHRestBits,
        compressionLevel: Int32 = SPZConstants.defaultZstdCompressionLevel
    ) {
        self.version = version
        self.sourceCoordinateSystem = sourceCoordinateSystem
        self.fractionalBits = fractionalBits
        self.antialiased = antialiased
        self.sh1Bits = sh1Bits
        self.shRestBits = shRestBits
        self.compressionLevel = compressionLevel
    }
}

/// Options controlling SPZ decoding.
public struct SPZDecodeOptions: Sendable, Equatable {
    /// Desired coordinate system for decoded points (`.rdf` for SplatStereo / MetalSceneRenderer).
    public var targetCoordinateSystem: SplatCoordinateSystem

    public init(targetCoordinateSystem: SplatCoordinateSystem = .rdf) {
        self.targetCoordinateSystem = targetCoordinateSystem
    }
}

// MARK: - Low-Level Compression Wrappers (ZSTD via static CZstd, Gzip via system libz)

enum SPZCompression {
    static var zstdVersionNumber: UInt32 {
        czstd_version_number()
    }

    static func compressZstd(_ src: Data, level: Int32) throws -> Data {
        let bound = czstd_compress_bound(src.count)
        var out = Data(count: bound)
        let compressedSize: Int = try src.withUnsafeBytes { srcRaw in
            try out.withUnsafeMutableBytes { dstRaw in
                guard let dstBase = dstRaw.baseAddress else {
                    throw SPZError.zstdCompressionFailed("Failed to allocate destination buffer")
                }
                // Pass a non-null pointer even when src is empty.
                let srcBase = srcRaw.baseAddress ?? UnsafeRawPointer(dstBase)
                let res = czstd_compress(dstBase, bound, srcBase, src.count, level)
                if czstd_is_error(res) != 0 {
                    let msg = czstd_get_error_name(res).map { String(cString: $0) } ?? "unknown error"
                    throw SPZError.zstdCompressionFailed(msg)
                }
                return Int(res)
            }
        }
        out.count = compressedSize
        return out
    }

    static func decompressZstd(_ src: UnsafeRawBufferPointer, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0 else {
            throw SPZError.zstdDecompressionFailed("Negative expected size")
        }
        var out = Data(count: expectedSize)
        if expectedSize == 0 {
            return out
        }
        guard let srcBase = src.baseAddress, src.count > 0 else {
            throw SPZError.zstdDecompressionFailed("Empty compressed source buffer")
        }
        try out.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else {
                throw SPZError.zstdDecompressionFailed("Failed to allocate output buffer")
            }
            let res = czstd_decompress(dstBase, expectedSize, srcBase, src.count)
            if czstd_is_error(res) != 0 {
                let msg = czstd_get_error_name(res).map { String(cString: $0) } ?? "unknown error"
                throw SPZError.zstdDecompressionFailed(msg)
            }
            if Int(res) != expectedSize {
                throw SPZError.zstdDecompressionFailed("Decompressed size \(res) != expected \(expectedSize)")
            }
        }
        return out
    }

    static func decompressGzip(_ src: Data, maxOutputBytes: Int) throws -> Data {
        guard !src.isEmpty else {
            throw SPZError.gzipDecompressionFailed("Empty Gzip input")
        }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            16 + MAX_WBITS,
            zlibVersion(),
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw SPZError.gzipDecompressionFailed("inflateInit2 failed with status \(initStatus)")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(maxOutputBytes, max(4096, src.count * 3)))
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        try src.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                throw SPZError.gzipDecompressionFailed("Invalid source buffer")
            }
            var inputOffset = 0
            let totalInput = rawBuf.count
            var finished = false

            while !finished {
                if stream.avail_in == 0 && inputOffset < totalInput {
                    let nextChunk = min(totalInput - inputOffset, Int(UInt32.max / 2))
                    stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: inputOffset))
                    stream.avail_in = uInt(nextChunk)
                    inputOffset += nextChunk
                }

                let status: Int32 = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        throw SPZError.gzipDecompressionFailed("Decompressed size exceeds safety limit (\(maxOutputBytes) bytes)")
                    }
                    output.append(contentsOf: chunk[0..<produced])
                }

                if status == Z_STREAM_END {
                    finished = true
                } else if status != Z_OK {
                    throw SPZError.gzipDecompressionFailed("inflate failed with status \(status)")
                } else if produced == 0 && stream.avail_in == 0 && inputOffset >= totalInput {
                    throw SPZError.gzipDecompressionFailed("Truncated Gzip stream (unexpected EOF)")
                }
            }
        }
        return output
    }

    static func compressGzip(_ src: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            16 + MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            zlibVersion(),
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw SPZError.gzipCompressionFailed("deflateInit2 failed with status \(initStatus)")
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(max(256, src.count / 3))
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        try src.withUnsafeBytes { rawBuf in
            var inputOffset = 0
            let totalInput = rawBuf.count
            var finished = false

            while !finished {
                if stream.avail_in == 0 && inputOffset < totalInput,
                   let base = rawBuf.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                    let nextChunk = min(totalInput - inputOffset, Int(UInt32.max / 2))
                    stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: inputOffset))
                    stream.avail_in = uInt(nextChunk)
                    inputOffset += nextChunk
                }
                let flushMode = (inputOffset >= totalInput) ? Z_FINISH : Z_NO_FLUSH
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, flushMode)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }

                if status == Z_STREAM_END {
                    finished = true
                } else if status != Z_OK {
                    throw SPZError.gzipCompressionFailed("deflate failed with status \(status)")
                }
            }
        }
        return output
    }
}
