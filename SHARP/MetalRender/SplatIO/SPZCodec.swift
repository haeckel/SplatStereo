import Foundation
import simd

/// Decoded, uncompressed per-attribute packed byte buffers of an SPZ file (v1–v4).
public struct SPZPackedCloud: Sendable {
    public let header: SPZHeader
    public let positions: Data
    public let alphas: Data
    public let colors: Data
    public let scales: Data
    public let rotations: Data
    public let sh: Data
}

/// Pure Swift encoder and decoder for Niantic SPZ v4 (parallel ZSTD multi-stream)
/// with full read compatibility for legacy SPZ v1–v3 (Gzip single-stream).
public enum SPZCodec {

    // MARK: - Public API

    /// Inspects the header of an SPZ v4 or legacy v1–v3 byte buffer.
    /// For v4 files this reads only the plaintext header (+ optional extension zone) without decompressing streams.
    public static func inspectHeader(from data: Data) throws -> SPZHeader {
        guard data.count >= 4 else {
            throw SPZError.invalidMagic
        }
        let magic = readUInt32LE(data, at: 0)
        if magic == SPZConstants.magic {
            return try parseV4Header(from: data)
        } else if data[0] == SPZConstants.gzipMagic0 && data[1] == SPZConstants.gzipMagic1 {
            let maxGzipBytes = cappedMaxDecompressedBytes(forCompressedSize: data.count)
            let decompressed = try SPZCompression.decompressGzip(data, maxOutputBytes: maxGzipBytes)
            let (header, _) = try parseLegacyHeaderAndExtCoordinateSystem(from: decompressed)
            return header
        } else {
            throw SPZError.invalidMagic
        }
    }

    /// Decodes SPZ bytes (v4 ZSTD or legacy v1–v3 Gzip) into decompressed packed attribute buffers.
    public static func decodePacked(from data: Data) throws -> SPZPackedCloud {
        guard data.count >= 4 else {
            throw SPZError.invalidMagic
        }
        let magic = readUInt32LE(data, at: 0)
        if magic == SPZConstants.magic {
            return try decodeV4Packed(from: data)
        } else if data[0] == SPZConstants.gzipMagic0 && data[1] == SPZConstants.gzipMagic1 {
            return try decodeLegacyGzipPacked(from: data)
        } else {
            throw SPZError.invalidMagic
        }
    }

    /// Decodes SPZ bytes (v1–v4) directly into `[SplatPoint]` in `options.targetCoordinateSystem`.
    public static func decode(_ data: Data, options: SPZDecodeOptions = SPZDecodeOptions()) throws -> [SplatPoint] {
        let packed = try decodePacked(from: data)
        return unpackToSplatPoints(packed, options: options)
    }

    /// Encodes `[SplatPoint]` into SPZ bytes (v4 ZSTD multi-stream by default; v2/v3 Gzip also supported).
    public static func encode(_ points: [SplatPoint], options: SPZEncodeOptions = SPZEncodeOptions()) throws -> Data {
        guard !points.isEmpty else {
            throw SPZError.emptyPointCloud
        }
        guard options.version >= 2 && options.version <= SPZConstants.latestVersion else {
            throw SPZError.unsupportedVersion(options.version)
        }
        guard (1...8).contains(options.sh1Bits), (1...8).contains(options.shRestBits) else {
            throw SPZError.invalidQuantizationBits(sh1Bits: options.sh1Bits, shRestBits: options.shRestBits)
        }
        guard options.fractionalBits <= 24 else {
            throw SPZError.invalidHeader("fractionalBits \(options.fractionalBits) exceeds 24")
        }

        let packed = packSplatPoints(points, options: options)
        if options.version >= SPZConstants.minZstdVersion {
            return try serializeV4(packed, compressionLevel: options.compressionLevel)
        } else {
            return try serializeLegacyGzip(packed)
        }
    }

    // MARK: - Packing (SplatPoint -> Packed Attribute Streams)

    private static func packSplatPoints(_ points: [SplatPoint], options: SPZEncodeOptions) -> SPZPackedCloud {
        let numPoints = points.count
        var maxDegree: SHDegree = .sh0
        for p in points {
            let d = p.color.shDegree
            if d > maxDegree { maxDegree = d }
        }
        let shDegree = Int(maxDegree.rawValue)
        let shDim = SPZConstants.dimForDegree(shDegree)
        let usesSmallestThree = options.version >= SPZConstants.minSmallestThreeVersion
        let rotationBytesPerPoint = usesSmallestThree ? 4 : 3
        let shBytesPerPoint = shDim * 3
        let fractionalBits = Int(options.fractionalBits)
        let posScale = Float(1 << fractionalBits)

        let converter = SplatCoordinateConverter(from: options.sourceCoordinateSystem, to: .rub)

        var positions = Data(count: numPoints * 9)
        var alphas = Data(count: numPoints)
        var colors = Data(count: numPoints * 3)
        var scales = Data(count: numPoints * 3)
        var rotations = Data(count: numPoints * rotationBytesPerPoint)
        var sh = Data(count: numPoints * shBytesPerPoint)

        let sh1Bucket = Int32(1 << (8 - Int(options.sh1Bits)))
        let shRestBucket = Int32(1 << (8 - Int(options.shRestBits)))

        positions.withUnsafeMutableBytes { posRaw in
            alphas.withUnsafeMutableBytes { alphaRaw in
                colors.withUnsafeMutableBytes { colorRaw in
                    scales.withUnsafeMutableBytes { scaleRaw in
                        rotations.withUnsafeMutableBytes { rotRaw in
                            sh.withUnsafeMutableBytes { shRaw in
                                let posPtr = posRaw.bindMemory(to: UInt8.self).baseAddress!
                                let alphaPtr = alphaRaw.bindMemory(to: UInt8.self).baseAddress!
                                let colorPtr = colorRaw.bindMemory(to: UInt8.self).baseAddress!
                                let scalePtr = scaleRaw.bindMemory(to: UInt8.self).baseAddress!
                                let rotPtr = rotRaw.bindMemory(to: UInt8.self).baseAddress!
                                let shPtr = shBytesPerPoint > 0 ? shRaw.bindMemory(to: UInt8.self).baseAddress! : nil

                                var shScratch = [Float](repeating: 0, count: max(1, shDim))

                                for i in 0..<numPoints {
                                    let pt = points[i]

                                    // 1. Position (24-bit signed fixed point, LE)
                                    let convPos = converter.convertPosition(pt.position) * posScale
                                    let pBase = i * 9
                                    writeInt24LE(clampedInt24(roundf(convPos.x)), to: posPtr.advanced(by: pBase))
                                    writeInt24LE(clampedInt24(roundf(convPos.y)), to: posPtr.advanced(by: pBase + 3))
                                    writeInt24LE(clampedInt24(roundf(convPos.z)), to: posPtr.advanced(by: pBase + 6))

                                    // 2. Alpha (uint8 linear 0...255)
                                    let alphaLinear: Float
                                    switch pt.opacity {
                                    case let .linearUInt8(u8):
                                        alphaPtr[i] = u8
                                    case .logitFloat, .linearFloat:
                                        alphaLinear = pt.opacity.asLinearFloat
                                        alphaPtr[i] = toUint8(alphaLinear * 255.0)
                                    }

                                    // 3. Color (SH0 scaled by colorScale = 0.15)
                                    let sh0 = pt.color.sh0
                                    let cBase = i * 3
                                    colorPtr[cBase + 0] = toUint8(sh0.x * (SPZConstants.colorScale * 255.0) + (0.5 * 255.0))
                                    colorPtr[cBase + 1] = toUint8(sh0.y * (SPZConstants.colorScale * 255.0) + (0.5 * 255.0))
                                    colorPtr[cBase + 2] = toUint8(sh0.z * (SPZConstants.colorScale * 255.0) + (0.5 * 255.0))

                                    // 4. Scales (log scale: (s + 10) * 16)
                                    let logScale = pt.scale.asExponent
                                    let sBase = i * 3
                                    scalePtr[sBase + 0] = toUint8((logScale.x + 10.0) * 16.0)
                                    scalePtr[sBase + 1] = toUint8((logScale.y + 10.0) * 16.0)
                                    scalePtr[sBase + 2] = toUint8((logScale.z + 10.0) * 16.0)

                                    // 5. Rotation quaternion (normalized, xyzw order, coordinate-converted)
                                    let qNorm = safeNormalizedQuaternionXYZW(pt.rotation.vector)
                                    let qConv = converter.convertQuaternionXYZW(qNorm)
                                    if usesSmallestThree {
                                        packQuaternionSmallestThree(qConv, to: rotPtr.advanced(by: i * 4))
                                    } else {
                                        packQuaternionFirstThree(qConv, to: rotPtr.advanced(by: i * 3))
                                    }

                                    // 6. Higher-order Spherical Harmonics (interleaved RGB per coefficient)
                                    if shDegree > 0, let shOut = shPtr {
                                        let allSH = pt.color.asSphericalHarmonicFloat
                                        let outBase = i * shBytesPerPoint
                                        for channel in 0..<3 {
                                            for k in 0..<shDim {
                                                let idx = k + 1
                                                if idx < allSH.count {
                                                    let trip = allSH[idx]
                                                    shScratch[k] = (channel == 0) ? trip.x : ((channel == 1) ? trip.y : trip.z)
                                                } else {
                                                    shScratch[k] = 0.0
                                                }
                                            }
                                            shScratch.withUnsafeMutableBufferPointer { buf in
                                                converter.convertSHChannelInPlace(buf, shDegree: shDegree)
                                            }
                                            for k in 0..<shDim {
                                                let bucket = (k < 3) ? sh1Bucket : shRestBucket
                                                shOut[outBase + k * 3 + channel] = quantizeSH(shScratch[k], bucketSize: bucket)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let numStreams = shDegree > 0 ? 6 : 5
        let header = SPZHeader(
            version: options.version,
            numPoints: numPoints,
            shDegree: shDegree,
            fractionalBits: fractionalBits,
            antialiased: options.antialiased,
            hasExtensions: false,
            numStreams: numStreams,
            tocByteOffset: SPZConstants.v4HeaderSize,
            storageCoordinateSystem: .rub
        )
        return SPZPackedCloud(
            header: header,
            positions: positions,
            alphas: alphas,
            colors: colors,
            scales: scales,
            rotations: rotations,
            sh: sh
        )
    }

    // MARK: - Unpacking (Packed Attribute Streams -> [SplatPoint])

    public static func unpackToSplatPoints(_ packed: SPZPackedCloud, options: SPZDecodeOptions) -> [SplatPoint] {
        let header = packed.header
        let numPoints = header.numPoints
        guard numPoints > 0 else { return [] }

        let converter = SplatCoordinateConverter(
            from: header.storageCoordinateSystem,
            to: options.targetCoordinateSystem
        )
        let usesFloat16 = header.usesFloat16Positions
        let usesSmallestThree = header.usesQuaternionSmallestThree
        let posScale: Float = 1.0 / Float(1 << header.fractionalBits)
        let storedSHDegree = header.shDegree
        let storedSHDim = SPZConstants.dimForDegree(storedSHDegree)
        // SplatPoint supports SH0..SH3 (max 15 higher-order coefficients).
        // SH4 files are safely clamped to SH3 after full stream validation.
        let clampedSHDegree = min(storedSHDegree, 3)
        let clampedSHDim = SPZConstants.dimForDegree(clampedSHDegree)

        var points = [SplatPoint]()
        points.reserveCapacity(numPoints)

        packed.positions.withUnsafeBytes { posRaw in
            packed.alphas.withUnsafeBytes { alphaRaw in
                packed.colors.withUnsafeBytes { colorRaw in
                    packed.scales.withUnsafeBytes { scaleRaw in
                        packed.rotations.withUnsafeBytes { rotRaw in
                            packed.sh.withUnsafeBytes { shRaw in
                                let posPtr = posRaw.bindMemory(to: UInt8.self).baseAddress!
                                let alphaPtr = alphaRaw.bindMemory(to: UInt8.self).baseAddress!
                                let colorPtr = colorRaw.bindMemory(to: UInt8.self).baseAddress!
                                let scalePtr = scaleRaw.bindMemory(to: UInt8.self).baseAddress!
                                let rotPtr = rotRaw.bindMemory(to: UInt8.self).baseAddress!
                                let shPtr = storedSHDim > 0 ? shRaw.bindMemory(to: UInt8.self).baseAddress! : nil

                                var shR = [Float](repeating: 0, count: max(1, storedSHDim))
                                var shG = [Float](repeating: 0, count: max(1, storedSHDim))
                                var shB = [Float](repeating: 0, count: max(1, storedSHDim))

                                for i in 0..<numPoints {
                                    // 1. Position
                                    let rawPos: SIMD3<Float>
                                    if usesFloat16 {
                                        let base = i * 6
                                        rawPos = SIMD3<Float>(
                                            Float(Float16(bitPattern: readUInt16LE(posPtr, at: base))),
                                            Float(Float16(bitPattern: readUInt16LE(posPtr, at: base + 2))),
                                            Float(Float16(bitPattern: readUInt16LE(posPtr, at: base + 4)))
                                        )
                                    } else {
                                        let base = i * 9
                                        rawPos = SIMD3<Float>(
                                            Float(readInt24LE(posPtr, at: base)) * posScale,
                                            Float(readInt24LE(posPtr, at: base + 3)) * posScale,
                                            Float(readInt24LE(posPtr, at: base + 6)) * posScale
                                        )
                                    }
                                    let position = converter.convertPosition(rawPos)

                                    // 2. Alpha (preserved losslessly as linearUInt8)
                                    let opacity = SplatPoint.Opacity.linearUInt8(alphaPtr[i])

                                    // 3. Color (SH0)
                                    let cBase = i * 3
                                    let sh0 = SIMD3<Float>(
                                        ((Float(colorPtr[cBase + 0]) / 255.0) - 0.5) / SPZConstants.colorScale,
                                        ((Float(colorPtr[cBase + 1]) / 255.0) - 0.5) / SPZConstants.colorScale,
                                        ((Float(colorPtr[cBase + 2]) / 255.0) - 0.5) / SPZConstants.colorScale
                                    )

                                    // 4. Scales (log space)
                                    let sBase = i * 3
                                    let scale = SplatPoint.Scale.exponent(SIMD3<Float>(
                                        Float(scalePtr[sBase + 0]) / 16.0 - 10.0,
                                        Float(scalePtr[sBase + 1]) / 16.0 - 10.0,
                                        Float(scalePtr[sBase + 2]) / 16.0 - 10.0
                                    ))

                                    // 5. Rotation
                                    let qRaw: SIMD4<Float>
                                    if usesSmallestThree {
                                        qRaw = unpackQuaternionSmallestThree(from: rotPtr.advanced(by: i * 4))
                                    } else {
                                        qRaw = unpackQuaternionFirstThree(from: rotPtr.advanced(by: i * 3))
                                    }
                                    let rotation = simd_quatf(vector: converter.convertQuaternionXYZW(qRaw))

                                    // 6. SH coefficients (SH0 + optional higher bands)
                                    let color: SplatPoint.Color
                                    if storedSHDim > 0, let shBasePtr = shPtr {
                                        let base = i * storedSHDim * 3
                                        for k in 0..<storedSHDim {
                                            shR[k] = unquantizeSH(shBasePtr[base + k * 3 + 0])
                                            shG[k] = unquantizeSH(shBasePtr[base + k * 3 + 1])
                                            shB[k] = unquantizeSH(shBasePtr[base + k * 3 + 2])
                                        }
                                        shR.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: storedSHDegree) }
                                        shG.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: storedSHDegree) }
                                        shB.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: storedSHDegree) }

                                        var coeffs = [SIMD3<Float>]()
                                        coeffs.reserveCapacity(1 + clampedSHDim)
                                        coeffs.append(sh0)
                                        for k in 0..<clampedSHDim {
                                            coeffs.append(SIMD3<Float>(shR[k], shG[k], shB[k]))
                                        }
                                        color = .sphericalHarmonicFloat(coeffs)
                                    } else {
                                        color = .sphericalHarmonicFloat([sh0])
                                    }

                                    points.append(SplatPoint(
                                        position: position,
                                        color: color,
                                        opacity: opacity,
                                        scale: scale,
                                        rotation: rotation
                                    ))
                                }
                            }
                        }
                    }
                }
            }
        }

        return points
    }

    // MARK: - V4 Serialization / Deserialization (Parallel ZSTD Multi-Stream)

    private static func serializeV4(_ packed: SPZPackedCloud, compressionLevel: Int32) throws -> Data {
        var rawStreams: [Data] = [
            packed.positions,
            packed.alphas,
            packed.colors,
            packed.scales,
            packed.rotations
        ]
        if !packed.sh.isEmpty {
            rawStreams.append(packed.sh)
        }

        let streamCount = rawStreams.count
        var compressedStreams = [Data?](repeating: nil, count: streamCount)
        var firstError: Error? = nil
        let errorLock = NSLock()

        // Compress all 5-6 attribute streams in parallel across Apple Silicon cores.
        compressedStreams.withUnsafeMutableBufferPointer { outBuf in
            DispatchQueue.concurrentPerform(iterations: streamCount) { idx in
                do {
                    let c = try SPZCompression.compressZstd(rawStreams[idx], level: compressionLevel)
                    outBuf[idx] = c
                } catch {
                    errorLock.lock()
                    if firstError == nil { firstError = error }
                    errorLock.unlock()
                }
            }
        }
        if let err = firstError {
            throw err
        }

        let finalCompressed = compressedStreams.compactMap { $0 }
        guard finalCompressed.count == streamCount else {
            throw SPZError.zstdCompressionFailed("Incomplete parallel compression result")
        }

        let tocByteOffset = SPZConstants.v4HeaderSize
        let tocBytes = streamCount * SPZConstants.tocEntrySize
        let totalPayload = finalCompressed.reduce(0) { $0 + $1.count }

        var out = Data()
        out.reserveCapacity(tocByteOffset + tocBytes + totalPayload)

        // 32-byte NgspFileHeader (little-endian)
        appendUInt32LE(SPZConstants.magic, to: &out)
        appendUInt32LE(packed.header.version, to: &out)
        appendUInt32LE(UInt32(packed.header.numPoints), to: &out)
        out.append(UInt8(packed.header.shDegree))
        out.append(UInt8(packed.header.fractionalBits))
        let flags: UInt8 = packed.header.antialiased ? SPZConstants.flagAntialiased : 0
        out.append(flags)
        out.append(UInt8(streamCount))
        appendUInt32LE(UInt32(tocByteOffset), to: &out)
        out.append(contentsOf: [UInt8](repeating: 0, count: 12)) // reserved[12]

        // Table of Contents: N × [compressedSize u64, uncompressedSize u64]
        for i in 0..<streamCount {
            appendUInt64LE(UInt64(finalCompressed[i].count), to: &out)
            appendUInt64LE(UInt64(rawStreams[i].count), to: &out)
        }

        // Concatenated independent ZSTD frames
        for chunk in finalCompressed {
            out.append(chunk)
        }

        return out
    }

    private static func parseV4Header(from data: Data) throws -> SPZHeader {
        guard data.count >= SPZConstants.v4HeaderSize else {
            throw SPZError.truncatedData("File shorter than 32-byte SPZ v4 header")
        }
        let magic = readUInt32LE(data, at: 0)
        guard magic == SPZConstants.magic else {
            throw SPZError.invalidMagic
        }
        let version = readUInt32LE(data, at: 4)
        guard version >= SPZConstants.minZstdVersion && version <= SPZConstants.latestVersion else {
            throw SPZError.unsupportedVersion(version)
        }
        let numPointsU32 = readUInt32LE(data, at: 8)
        let shDegreeU8 = data[12]
        let fractionalBitsU8 = data[13]
        let flags = data[14]
        let numStreamsU8 = data[15]
        let tocByteOffsetU32 = readUInt32LE(data, at: 16)

        guard Int(shDegreeU8) <= SPZConstants.shMaxDegree else {
            throw SPZError.unsupportedSHDegree(shDegreeU8)
        }
        guard fractionalBitsU8 <= 24 else {
            throw SPZError.invalidHeader("fractionalBits \(fractionalBitsU8) exceeds 24")
        }
        try validatePointCount(numPointsU32, shDegree: Int(shDegreeU8), fileSize: data.count)

        let tocByteOffset = Int(tocByteOffsetU32)
        guard tocByteOffset >= SPZConstants.v4HeaderSize, tocByteOffset <= data.count else {
            throw SPZError.invalidTOC("tocByteOffset \(tocByteOffset) is outside [32, \(data.count)]")
        }

        let hasExtensions = (flags & SPZConstants.flagHasExtensions) != 0
        var storageCoord: SplatCoordinateSystem = .rub
        if hasExtensions && tocByteOffset > SPZConstants.v4HeaderSize {
            let extRange = SPZConstants.v4HeaderSize..<tocByteOffset
            if let resolved = parseCoordinateSystemExtension(in: data, range: extRange) {
                storageCoord = resolved
            }
        }

        return SPZHeader(
            version: version,
            numPoints: Int(numPointsU32),
            shDegree: Int(shDegreeU8),
            fractionalBits: Int(fractionalBitsU8),
            antialiased: (flags & SPZConstants.flagAntialiased) != 0,
            hasExtensions: hasExtensions,
            numStreams: Int(numStreamsU8),
            tocByteOffset: tocByteOffset,
            storageCoordinateSystem: storageCoord
        )
    }

    private static func decodeV4Packed(from data: Data) throws -> SPZPackedCloud {
        let header = try parseV4Header(from: data)
        let numPoints = header.numPoints
        let shDim = SPZConstants.dimForDegree(header.shDegree)

        var expectedSizes: [Int] = [
            numPoints * 9, // positions
            numPoints,     // alphas
            numPoints * 3, // colors
            numPoints * 3, // scales
            numPoints * 4  // rotations (smallest-three)
        ]
        if shDim > 0 {
            expectedSizes.append(numPoints * shDim * 3) // sh
        }

        guard header.numStreams == expectedSizes.count else {
            throw SPZError.streamCountMismatch(expected: expectedSizes.count, actual: header.numStreams)
        }

        let tocSizeU64 = UInt64(header.numStreams) * UInt64(SPZConstants.tocEntrySize)
        let tocEndU64 = UInt64(header.tocByteOffset) + tocSizeU64
        guard tocEndU64 <= UInt64(data.count) else {
            throw SPZError.invalidTOC("TOC extends beyond end of file")
        }

        struct TOCEntry {
            let compressedOffset: Int
            let compressedSize: Int
            let uncompressedSize: Int
        }

        var entries: [TOCEntry] = []
        entries.reserveCapacity(header.numStreams)
        var currentOffset = Int(tocEndU64)

        for i in 0..<header.numStreams {
            let entryPos = header.tocByteOffset + i * SPZConstants.tocEntrySize
            let compSizeU64 = readUInt64LE(data, at: entryPos)
            let uncompSizeU64 = readUInt64LE(data, at: entryPos + 8)

            guard compSizeU64 <= UInt64(data.count - currentOffset) else {
                throw SPZError.invalidTOC("Stream \(i) compressed range exceeds file size")
            }
            let expected = expectedSizes[i]
            guard uncompSizeU64 == UInt64(expected) else {
                throw SPZError.streamSizeMismatch(
                    streamIndex: i,
                    expected: expected,
                    actual: Int(min(uncompSizeU64, UInt64(Int.max)))
                )
            }

            entries.append(TOCEntry(
                compressedOffset: currentOffset,
                compressedSize: Int(compSizeU64),
                uncompressedSize: expected
            ))
            currentOffset += Int(compSizeU64)
        }

        guard currentOffset == data.count else {
            throw SPZError.invalidTOC("Compressed stream total (\(currentOffset)) != file size (\(data.count))")
        }

        // Decompress all core streams in parallel.
        var results = [Data?](repeating: nil, count: entries.count)
        var firstError: Error? = nil
        let errorLock = NSLock()

        data.withUnsafeBytes { rawData in
            guard let base = rawData.baseAddress else { return }
            results.withUnsafeMutableBufferPointer { resBuf in
                DispatchQueue.concurrentPerform(iterations: entries.count) { i in
                    let entry = entries[i]
                    let slice = UnsafeRawBufferPointer(
                        start: base.advanced(by: entry.compressedOffset),
                        count: entry.compressedSize
                    )
                    do {
                        resBuf[i] = try SPZCompression.decompressZstd(slice, expectedSize: entry.uncompressedSize)
                    } catch {
                        errorLock.lock()
                        if firstError == nil { firstError = error }
                        errorLock.unlock()
                    }
                }
            }
        }

        if let err = firstError {
            throw err
        }

        let buffers = results.compactMap { $0 }
        guard buffers.count == entries.count else {
            throw SPZError.zstdDecompressionFailed("Missing decompressed attribute stream")
        }

        return SPZPackedCloud(
            header: header,
            positions: buffers[0],
            alphas: buffers[1],
            colors: buffers[2],
            scales: buffers[3],
            rotations: buffers[4],
            sh: buffers.count > 5 ? buffers[5] : Data()
        )
    }

    // MARK: - Legacy v1–v3 Serialization / Deserialization (Single-Stream Gzip)

    private static func serializeLegacyGzip(_ packed: SPZPackedCloud) throws -> Data {
        let total = SPZConstants.legacyHeaderSize
            + packed.positions.count
            + packed.alphas.count
            + packed.colors.count
            + packed.scales.count
            + packed.rotations.count
            + packed.sh.count

        var raw = Data()
        raw.reserveCapacity(total)
        appendUInt32LE(SPZConstants.magic, to: &raw)
        appendUInt32LE(packed.header.version, to: &raw)
        appendUInt32LE(UInt32(packed.header.numPoints), to: &raw)
        raw.append(UInt8(packed.header.shDegree))
        raw.append(UInt8(packed.header.fractionalBits))
        raw.append(packed.header.antialiased ? SPZConstants.flagAntialiased : 0)
        raw.append(0) // reserved

        raw.append(packed.positions)
        raw.append(packed.alphas)
        raw.append(packed.colors)
        raw.append(packed.scales)
        raw.append(packed.rotations)
        raw.append(packed.sh)

        return try SPZCompression.compressGzip(raw)
    }

    private static func parseLegacyHeaderAndExtCoordinateSystem(from decompressed: Data) throws -> (SPZHeader, Int) {
        guard decompressed.count >= SPZConstants.legacyHeaderSize else {
            throw SPZError.truncatedData("Decompressed legacy SPZ shorter than 16-byte header")
        }
        let magic = readUInt32LE(decompressed, at: 0)
        guard magic == SPZConstants.magic else {
            throw SPZError.invalidMagic
        }
        let version = readUInt32LE(decompressed, at: 4)
        guard version >= 1 && version <= SPZConstants.latestVersion else {
            throw SPZError.unsupportedVersion(version)
        }
        let numPointsU32 = readUInt32LE(decompressed, at: 8)
        let shDegreeU8 = decompressed[12]
        let fractionalBitsU8 = decompressed[13]
        let flags = decompressed[14]

        guard Int(shDegreeU8) <= SPZConstants.shMaxDegree else {
            throw SPZError.unsupportedSHDegree(shDegreeU8)
        }
        guard fractionalBitsU8 <= 24 else {
            throw SPZError.invalidHeader("fractionalBits \(fractionalBitsU8) exceeds 24")
        }
        let remaining = decompressed.count - SPZConstants.legacyHeaderSize
        guard numPointsU32 > 0,
              numPointsU32 <= UInt32(Int32.max),
              UInt64(numPointsU32) <= UInt64(remaining) / SPZConstants.minBytesPerPoint else {
            throw SPZError.invalidPointCount(numPointsU32)
        }

        let numPoints = Int(numPointsU32)
        let shDegree = Int(shDegreeU8)
        let shDim = SPZConstants.dimForDegree(shDegree)
        let posBytes = numPoints * (version == 1 ? 6 : 9)
        let alphaBytes = numPoints
        let colorBytes = numPoints * 3
        let scaleBytes = numPoints * 3
        let rotBytes = numPoints * (version >= SPZConstants.minSmallestThreeVersion ? 4 : 3)
        let shBytes = numPoints * shDim * 3

        let coreEnd = SPZConstants.legacyHeaderSize + posBytes + alphaBytes + colorBytes + scaleBytes + rotBytes + shBytes
        guard coreEnd <= decompressed.count else {
            throw SPZError.truncatedData("Legacy SPZ body truncated (needed \(coreEnd) bytes, got \(decompressed.count))")
        }

        let hasExtensions = (flags & SPZConstants.flagHasExtensions) != 0
        var storageCoord: SplatCoordinateSystem = .rub
        if hasExtensions && coreEnd < decompressed.count {
            if let resolved = parseCoordinateSystemExtension(in: decompressed, range: coreEnd..<decompressed.count) {
                storageCoord = resolved
            }
        }

        let header = SPZHeader(
            version: version,
            numPoints: numPoints,
            shDegree: shDegree,
            fractionalBits: Int(fractionalBitsU8),
            antialiased: (flags & SPZConstants.flagAntialiased) != 0,
            hasExtensions: hasExtensions,
            numStreams: shDim > 0 ? 6 : 5,
            tocByteOffset: SPZConstants.legacyHeaderSize,
            storageCoordinateSystem: storageCoord
        )
        return (header, coreEnd)
    }

    private static func decodeLegacyGzipPacked(from data: Data) throws -> SPZPackedCloud {
        let maxGzipBytes = cappedMaxDecompressedBytes(forCompressedSize: data.count)
        let decompressed = try SPZCompression.decompressGzip(data, maxOutputBytes: maxGzipBytes)
        let (header, _) = try parseLegacyHeaderAndExtCoordinateSystem(from: decompressed)

        let numPoints = header.numPoints
        let shDim = SPZConstants.dimForDegree(header.shDegree)
        let posBytes = numPoints * (header.usesFloat16Positions ? 6 : 9)
        let alphaBytes = numPoints
        let colorBytes = numPoints * 3
        let scaleBytes = numPoints * 3
        let rotBytes = numPoints * (header.usesQuaternionSmallestThree ? 4 : 3)
        let shBytes = numPoints * shDim * 3

        var offset = SPZConstants.legacyHeaderSize
        let positions = decompressed.subdata(in: offset..<(offset + posBytes)); offset += posBytes
        let alphas = decompressed.subdata(in: offset..<(offset + alphaBytes)); offset += alphaBytes
        let colors = decompressed.subdata(in: offset..<(offset + colorBytes)); offset += colorBytes
        let scales = decompressed.subdata(in: offset..<(offset + scaleBytes)); offset += scaleBytes
        let rotations = decompressed.subdata(in: offset..<(offset + rotBytes)); offset += rotBytes
        let sh = shBytes > 0 ? decompressed.subdata(in: offset..<(offset + shBytes)) : Data()

        return SPZPackedCloud(
            header: header,
            positions: positions,
            alphas: alphas,
            colors: colors,
            scales: scales,
            rotations: rotations,
            sh: sh
        )
    }

    // MARK: - Extension Zone Scanner (SPZ_ADOBE_coordinate_system)

    private static func parseCoordinateSystemExtension(in data: Data, range: Range<Int>) -> SplatCoordinateSystem? {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            let extType = readUInt32LE(data, at: cursor)
            let byteLength = Int(readUInt32LE(data, at: cursor + 4))
            cursor += 8
            guard byteLength >= 0, cursor + byteLength <= range.upperBound else {
                break
            }
            if extType == SPZConstants.adobeCoordinateSystemExtensionType && byteLength == 4 {
                let rawCoord = readUInt32LE(data, at: cursor)
                if let coord = SplatCoordinateSystem(rawValue: rawCoord) {
                    return coord.resolvedForSPZStorage
                }
            }
            cursor += byteLength
        }
        return nil
    }

    // MARK: - Quantization / Bit-Packing Helpers (Exact Niantic Parity)

    @inline(__always)
    static func toUint8(_ x: Float) -> UInt8 {
        if !x.isFinite { return 0 }
        let rounded = roundf(x)
        if rounded <= 0 { return 0 }
        if rounded >= 255 { return 255 }
        return UInt8(rounded)
    }

    @inline(__always)
    static func quantizeSH(_ x: Float, bucketSize: Int32) -> UInt8 {
        let clampedX = x.isFinite ? min(max(x, -4.0), 4.0) : 0.0
        var q = Int32(roundf(clampedX * 128.0) + 128.0)
        q = (q + bucketSize / 2) / bucketSize * bucketSize
        if q < 0 { return 0 }
        if q > 255 { return 255 }
        return UInt8(q)
    }

    @inline(__always)
    public static func unquantizeSH(_ x: UInt8) -> Float {
        (Float(x) - 128.0) / 128.0
    }

    @inline(__always)
    static func clampedInt24(_ x: Float) -> Int32 {
        if !x.isFinite { return 0 }
        let minVal: Float = -8_388_608.0 // -2^23
        let maxVal: Float = 8_388_607.0  //  2^23 - 1
        return Int32(min(max(x, minVal), maxVal))
    }

    @inline(__always)
    static func writeInt24LE(_ value: Int32, to dst: UnsafeMutablePointer<UInt8>) {
        let bits = UInt32(bitPattern: value)
        dst[0] = UInt8(bits & 0xFF)
        dst[1] = UInt8((bits >> 8) & 0xFF)
        dst[2] = UInt8((bits >> 16) & 0xFF)
    }

    @inline(__always)
    public static func readInt24LE(_ ptr: UnsafePointer<UInt8>, at offset: Int) -> Int32 {
        var fixed: UInt32 = UInt32(ptr[offset])
            | (UInt32(ptr[offset + 1]) << 8)
            | (UInt32(ptr[offset + 2]) << 16)
        if (fixed & 0x0080_0000) != 0 {
            fixed |= 0xFF00_0000
        }
        return Int32(bitPattern: fixed)
    }

    @inline(__always)
    public static func readUInt16LE(_ ptr: UnsafePointer<UInt8>, at offset: Int) -> UInt16 {
        UInt16(ptr[offset]) | (UInt16(ptr[offset + 1]) << 8)
    }

    @inline(__always)
    static func safeNormalizedQuaternionXYZW(_ q: SIMD4<Float>) -> SIMD4<Float> {
        let lenSq = simd_length_squared(q)
        if !lenSq.isFinite || lenSq < 1e-12 {
            return SIMD4<Float>(0, 0, 0, 1)
        }
        return q / sqrtf(lenSq)
    }

    /// Encodes a unit quaternion (`xyzw`) using SPZ v3/v4 smallest-three encoding (4 bytes LE).
    static func packQuaternionSmallestThree(_ q: SIMD4<Float>, to dst: UnsafeMutablePointer<UInt8>) {
        var iLargest = 0
        for i in 1..<4 {
            if abs(q[i]) > abs(q[iLargest]) {
                iLargest = i
            }
        }

        let negate = q[iLargest] < 0
        var comp: UInt32 = UInt32(iLargest)
        let maxMag: Float = 511.0 // (1 << 9) - 1

        for i in 0..<4 where i != iLargest {
            let negbit: UInt32 = ((q[i] < 0) != negate) ? 1 : 0
            let scaled = maxMag * (abs(q[i]) / SPZConstants.sqrt1_2) + 0.5
            let mag = UInt32(min(max(scaled, 0.0), maxMag))
            comp = (comp << 10) | (negbit << 9) | mag
        }

        dst[0] = UInt8(comp & 0xFF)
        dst[1] = UInt8((comp >> 8) & 0xFF)
        dst[2] = UInt8((comp >> 16) & 0xFF)
        dst[3] = UInt8((comp >> 24) & 0xFF)
    }

    /// Decodes a unit quaternion (`xyzw`) from SPZ v3/v4 smallest-three encoding (4 bytes LE).
    public static func unpackQuaternionSmallestThree(from ptr: UnsafePointer<UInt8>) -> SIMD4<Float> {
        var comp: UInt32 = UInt32(ptr[0])
            | (UInt32(ptr[1]) << 8)
            | (UInt32(ptr[2]) << 16)
            | (UInt32(ptr[3]) << 24)

        let cMask: UInt32 = 0x1FF // (1 << 9) - 1
        let iLargest = Int(comp >> 30)
        var q = SIMD4<Float>(0, 0, 0, 0)
        var sumSquares: Float = 0

        for i in stride(from: 3, through: 0, by: -1) where i != iLargest {
            let mag = comp & cMask
            let negbit = (comp >> 9) & 0x1
            comp >>= 10
            var val = SPZConstants.sqrt1_2 * Float(mag) / Float(cMask)
            if negbit == 1 {
                val = -val
            }
            q[i] = val
            sumSquares += val * val
        }
        q[iLargest] = sqrtf(max(0.0, 1.0 - sumSquares))
        return q
    }

    /// Encodes a unit quaternion (`xyzw`) using legacy SPZ v2 first-three encoding (3 bytes).
    static func packQuaternionFirstThree(_ q: SIMD4<Float>, to dst: UnsafeMutablePointer<UInt8>) {
        let signScale: Float = (q.w < 0) ? -127.5 : 127.5
        dst[0] = toUint8(q.x * signScale + 127.5)
        dst[1] = toUint8(q.y * signScale + 127.5)
        dst[2] = toUint8(q.z * signScale + 127.5)
    }

    /// Decodes a unit quaternion (`xyzw`) from legacy SPZ v2 first-three encoding (3 bytes).
    public static func unpackQuaternionFirstThree(from ptr: UnsafePointer<UInt8>) -> SIMD4<Float> {
        let x = Float(ptr[0]) / 127.5 - 1.0
        let y = Float(ptr[1]) / 127.5 - 1.0
        let z = Float(ptr[2]) / 127.5 - 1.0
        let w = sqrtf(max(0.0, 1.0 - (x * x + y * y + z * z)))
        return SIMD4<Float>(x, y, z, w)
    }

    // MARK: - Validation & Endian Helpers

    private static func validatePointCount(_ numPoints: UInt32, shDegree: Int, fileSize: Int) throws {
        guard numPoints > 0, numPoints <= UInt32(Int32.max) else {
            throw SPZError.invalidPointCount(numPoints)
        }
        let maxPoints = (UInt64(fileSize) * SPZConstants.maxCompressionRatio) / SPZConstants.minBytesPerPoint
        guard UInt64(numPoints) <= maxPoints else {
            throw SPZError.invalidPointCount(numPoints)
        }
        let perPoint = UInt64(max(9, SPZConstants.dimForDegree(shDegree) * 3))
        guard UInt64(numPoints) <= UInt64(Int.max) / perPoint else {
            throw SPZError.invalidPointCount(numPoints)
        }
    }

    private static func cappedMaxDecompressedBytes(forCompressedSize compressedSize: Int) -> Int {
        let prod = UInt64(max(compressedSize, 64)) * SPZConstants.maxCompressionRatio
        let ceiling: UInt64 = 2 * 1024 * 1024 * 1024 // 2 GiB safety cap for single-stream legacy gzip
        return Int(min(prod, ceiling))
    }

    @inline(__always)
    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    @inline(__always)
    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }

    @inline(__always)
    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    @inline(__always)
    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
