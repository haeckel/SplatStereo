import CZstd
import Foundation
import Metal
import simd
import XCTest
@testable import SplatStereo

final class SPZCodecTests: XCTestCase {

    // MARK: - Deterministic Pseudo-Random Generator (SplitMix64)

    private struct SplitMix64 {
        var state: UInt64
        init(seed: UInt64) { self.state = seed }
        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func nextUnitFloat() -> Float {
            Float(nextUInt64() >> 40) / Float(1 << 24)
        }
        mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
            range.lowerBound + nextUnitFloat() * (range.upperBound - range.lowerBound)
        }
    }

    /// Generates a realistic spatially coherent synthetic 3DGS cloud (mimicking a structured 3D surface
    /// rather than uniform white noise) so compression ratios reflect real scenes deterministically.
    private func makeSyntheticCloud(count: Int, shDegree: SHDegree, seed: UInt64) -> [SplatPoint] {
        var rng = SplitMix64(seed: seed)
        let extraCount = shDegree.extraCoefficientCount
        var points: [SplatPoint] = []
        points.reserveCapacity(count)

        let gridSide = max(1, Int(sqrt(Double(count))))
        for i in 0..<count {
            let gx = Float(i % gridSide) / Float(gridSide)
            let gy = Float(i / gridSide) / Float(gridSide)
            let px = (gx - 0.5) * 4.0 + rng.nextFloat(in: -0.005...0.005)
            let py = (gy - 0.5) * 3.0 + rng.nextFloat(in: -0.005...0.005)
            let pz = 2.0 + 0.5 * sinf(gx * 6.28318) * cosf(gy * 6.28318) + rng.nextFloat(in: -0.005...0.005)

            let r = min(max(0.15 + 0.7 * gx + rng.nextFloat(in: -0.02...0.02), 0.02), 0.98)
            let g = min(max(0.15 + 0.7 * gy + rng.nextFloat(in: -0.02...0.02), 0.02), 0.98)
            let b = min(max(0.25 + 0.5 * (1.0 - gx) + rng.nextFloat(in: -0.02...0.02), 0.02), 0.98)
            let sh0 = (SIMD3<Float>(r, g, b) - 0.5) * SplatPoint.Color.INV_SH_C0

            var coeffs: [SIMD3<Float>] = [sh0]
            if extraCount > 0 {
                coeffs.reserveCapacity(1 + extraCount)
                for k in 0..<extraCount {
                    let decay: Float = (k < 3) ? 0.35 : 0.18
                    let phase = Float(k + 1) * 0.7
                    let cr = decay * sinf(gx * 3.14 + phase)
                    let cg = decay * cosf(gy * 3.14 + phase)
                    let cb = decay * sinf((gx + gy) * 2.0 + phase)
                    coeffs.append(SIMD3<Float>(cr, cg, cb))
                }
            }

            let alphaLinear = min(max(0.1 + 0.85 * ((i % 7 == 0) ? rng.nextUnitFloat() : 0.85), 0.02), 0.98)
            let opacityLogit = logf(alphaLinear / (1.0 - alphaLinear))

            let logScale = SIMD3<Float>(
                -4.2 + 0.4 * sinf(gx * 3.14) + rng.nextFloat(in: -0.05...0.05),
                -4.5 + 0.4 * cosf(gy * 3.14) + rng.nextFloat(in: -0.05...0.05),
                -5.0 + rng.nextFloat(in: -0.05...0.05)
            )

            // Diverse unit quaternions across all 4 octants / largest-component indices
            let ax = rng.nextFloat(in: -1...1)
            let ay = rng.nextFloat(in: -1...1)
            let az = rng.nextFloat(in: -1...1)
            let aw = rng.nextFloat(in: -1...1)
            let qVec = simd_normalize(SIMD4<Float>(ax, ay, az, aw))
            let rot = simd_quatf(vector: qVec)

            points.append(SplatPoint(
                position: SIMD3<Float>(px, py, pz),
                color: .sphericalHarmonicFloat(coeffs),
                opacity: .logitFloat(opacityLogit),
                scale: .exponent(logScale),
                rotation: rot
            ))
        }
        return points
    }

    private func quaternionAngleDegrees(_ q1: simd_quatf, _ q2: simd_quatf) -> Float {
        let v1 = SIMD4<Double>(Double(q1.vector.x), Double(q1.vector.y), Double(q1.vector.z), Double(q1.vector.w))
        let v2 = SIMD4<Double>(Double(q2.vector.x), Double(q2.vector.y), Double(q2.vector.z), Double(q2.vector.w))
        let a = simd_normalize(v1)
        let bRaw = simd_normalize(v2)
        let b = (simd_dot(a, bRaw) < 0) ? -bRaw : bRaw
        let diff = simd_length(a - b)
        let sum = simd_length(a + b)
        let rad = 2.0 * atan2(diff, sum)
        return Float(rad * (180.0 / .pi))
    }

    private func standardBinaryPLYByteCount(pointCount: Int, shDegree: SHDegree) -> Int {
        // Standard 3DGS PLY vertex payload:
        // x,y,z(3) + f_dc(3) + f_rest(extra*3) + opacity(1) + scale(3) + rot(4) = (14 + extra*3) floats
        let floatsPerVertex = 14 + shDegree.extraCoefficientCount * 3
        let approxHeaderBytes = 320 + shDegree.extraCoefficientCount * 3 * 24
        return approxHeaderBytes + pointCount * floatsPerVertex * 4
    }

    // MARK: - 1. Static CZstd Linkage & Version Check

    func testStaticCZstdVersionAndRoundTrip() throws {
        XCTAssertGreaterThanOrEqual(SPZCompression.zstdVersionNumber, 10507, "Static CZstd v1.5.7+ should be linked")
        let sample = Data(repeating: 0x5A, count: 65_536) + Data((0..<4096).map { UInt8($0 & 0xFF) })
        let compressed = try SPZCompression.compressZstd(sample, level: 12)
        XCTAssertLessThan(compressed.count, sample.count / 10)
        let restored = try compressed.withUnsafeBytes { raw in
            try SPZCompression.decompressZstd(raw, expectedSize: sample.count)
        }
        XCTAssertEqual(restored, sample)
    }

    // MARK: - 2. SPZ v4 SH0 10,000-Point Round-Trip Accuracy & Compression Ratio

    func testSPZv4SH0RoundTripAccuracyAndCompressionRatio() throws {
        let count = 10_000
        let input = makeSyntheticCloud(count: count, shDegree: .sh0, seed: 2026_0301)
        let encoded = try SPZSceneWriter.encode(input, options: SPZEncodeOptions(antialiased: true))

        // Verify v4 plaintext header
        let header = try SPZCodec.inspectHeader(from: encoded)
        XCTAssertEqual(header.version, 4)
        XCTAssertEqual(header.numPoints, count)
        XCTAssertEqual(header.shDegree, 0)
        XCTAssertEqual(header.fractionalBits, 12)
        XCTAssertTrue(header.antialiased)
        XCTAssertFalse(header.hasExtensions)
        XCTAssertEqual(header.numStreams, 5)
        XCTAssertEqual(header.tocByteOffset, 32)
        XCTAssertEqual(header.storageCoordinateSystem, .rub)

        // Verify compression ratio vs binary PLY (>= 75% reduction)
        let plyBytes = standardBinaryPLYByteCount(pointCount: count, shDegree: .sh0)
        let reduction = 1.0 - Double(encoded.count) / Double(plyBytes)
        XCTAssertGreaterThanOrEqual(
            reduction,
            0.75,
            "SPZ v4 SH0 size (\(encoded.count) B) should reduce >=75% vs PLY (\(plyBytes) B); got \(String(format: "%.1f%%", reduction * 100))"
        )

        // Decode back to RDF and verify per-attribute quantization bounds
        let decoded = try SPZCodec.decode(encoded, options: SPZDecodeOptions(targetCoordinateSystem: .rdf))
        XCTAssertEqual(decoded.count, count)

        var maxPosErr: Float = 0
        var maxAlphaErr: Float = 0
        var maxScaleErr: Float = 0
        var maxRotErrDeg: Float = 0
        var maxColorErr: Float = 0

        for i in 0..<count {
            let a = input[i]
            let b = decoded[i]

            let posErr = simd_reduce_max(simd_abs(a.position - b.position))
            maxPosErr = max(maxPosErr, posErr)

            let alphaErr = abs(a.opacity.asLinearFloat - b.opacity.asLinearFloat)
            maxAlphaErr = max(maxAlphaErr, alphaErr)

            let scaleErr = simd_reduce_max(simd_abs(a.scale.asExponent - b.scale.asExponent))
            maxScaleErr = max(maxScaleErr, scaleErr)

            let rotErr = quaternionAngleDegrees(a.rotation, b.rotation)
            maxRotErrDeg = max(maxRotErrDeg, rotErr)

            let colorErr = simd_reduce_max(simd_abs(a.color.asSRGBFloat - b.color.asSRGBFloat))
            maxColorErr = max(maxColorErr, colorErr)
        }

        XCTAssertLessThan(maxPosErr, 1e-3, "Position round-trip error exceeded 1e-3 m: \(maxPosErr)")
        XCTAssertLessThanOrEqual(maxAlphaErr, (1.0 / 255.0) + 1e-3, "Alpha error too large: \(maxAlphaErr)")
        XCTAssertLessThanOrEqual(maxScaleErr, (1.0 / 16.0) + 1e-3, "Log-scale error too large: \(maxScaleErr)")
        XCTAssertLessThan(maxRotErrDeg, 0.5, "Quaternion smallest-three angle error exceeded 0.5 deg: \(maxRotErrDeg)")
        XCTAssertLessThanOrEqual(maxColorErr, 0.02, "sRGB color error exceeded 0.02: \(maxColorErr)")
        print(String(
            format: "[SPZ-Metrics] SH0 10k: PLY=%d B -> SPZ v4=%d B (%.1f%% reduction) | maxPos=%.6fm maxAlpha=%.5f maxScale=%.5f maxRot=%.4fdeg maxColor=%.5f",
            plyBytes, encoded.count, reduction * 100.0, maxPosErr, maxAlphaErr, maxScaleErr, maxRotErrDeg, maxColorErr
        ))
    }

    // MARK: - 3. SPZ v4 SH3 Round-Trip, Compression Ratio & All 16 Coordinate Systems

    func testSPZv4SH3RoundTripAndAll16CoordinateSystems() throws {
        let count = 10_000
        let input = makeSyntheticCloud(count: count, shDegree: .sh3, seed: 2026_0303)
        let encoded = try SPZSceneWriter.encode(input, options: SPZEncodeOptions())

        let header = try SPZCodec.inspectHeader(from: encoded)
        XCTAssertEqual(header.version, 4)
        XCTAssertEqual(header.shDegree, 3)
        XCTAssertEqual(header.numStreams, 6)

        let plyBytes = standardBinaryPLYByteCount(pointCount: count, shDegree: .sh3)
        let reduction = 1.0 - Double(encoded.count) / Double(plyBytes)
        XCTAssertGreaterThanOrEqual(
            reduction,
            0.75,
            "SPZ v4 SH3 size (\(encoded.count) B) should reduce >=75% vs PLY (\(plyBytes) B); got \(String(format: "%.1f%%", reduction * 100))"
        )

        let decoded = try SPZCodec.decode(encoded, options: SPZDecodeOptions(targetCoordinateSystem: .rdf))
        XCTAssertEqual(decoded.count, count)

        var maxSH1Err: Float = 0
        var maxSHRestErr: Float = 0
        for i in stride(from: 0, to: count, by: 5) {
            let aSH = input[i].color.asSphericalHarmonicFloat
            let bSH = decoded[i].color.asSphericalHarmonicFloat
            XCTAssertEqual(bSH.count, 16)
            for k in 1...3 {
                maxSH1Err = max(maxSH1Err, simd_reduce_max(simd_abs(aSH[k] - bSH[k])))
            }
            for k in 4...15 {
                maxSHRestErr = max(maxSHRestErr, simd_reduce_max(simd_abs(aSH[k] - bSH[k])))
            }
        }
        // sh1Bits = 5 -> step 8/128 = 0.0625; roundf(x*128) + bucket rounding theoretical max = 4.5/128 = 0.03515625
        // shRestBits = 4 -> step 16/128 = 0.125; theoretical max = 8.5/128 = 0.06640625
        XCTAssertLessThanOrEqual(maxSH1Err, (4.5 / 128.0) + 1e-4, "SH1 quantization error exceeded theoretical bound: \(maxSH1Err)")
        XCTAssertLessThanOrEqual(maxSHRestErr, (8.5 / 128.0) + 1e-4, "SH2/3 quantization error exceeded theoretical bound: \(maxSHRestErr)")
        print(String(
            format: "[SPZ-Metrics] SH3 10k: PLY=%d B -> SPZ v4=%d B (%.1f%% reduction) | maxSH1=%.6f maxSHRest=%.6f",
            plyBytes, encoded.count, reduction * 100.0, maxSH1Err, maxSHRestErr
        ))

        // Exhaustive all-16 coordinate-system round-trip (RDF -> target -> RDF)
        let testPos = SIMD3<Float>(1.25, -2.5, 3.75)
        let testQuat = simd_normalize(SIMD4<Float>(0.2, -0.4, 0.5, 0.74161985))
        let testSH: [Float] = (0..<24).map { Float($0 + 1) * 0.03 * (($0 % 2 == 0) ? 1.0 : -1.0) }

        for target in SplatCoordinateSystem.allCases where target != .unspecified {
            let fwd = SplatCoordinateConverter(from: .rdf, to: target)
            let inv = SplatCoordinateConverter(from: target, to: .rdf)

            let pRound = inv.convertPosition(fwd.convertPosition(testPos))
            XCTAssertLessThan(simd_distance(pRound, testPos), 1e-5, "Position round-trip failed for \(target)")

            let qRound = inv.convertQuaternionXYZW(fwd.convertQuaternionXYZW(testQuat))
            let qErr = quaternionAngleDegrees(simd_quatf(vector: testQuat), simd_quatf(vector: qRound))
            XCTAssertLessThan(qErr, 1e-3, "Quaternion round-trip failed for \(target)")

            var sh = testSH
            sh.withUnsafeMutableBufferPointer { fwd.convertSHChannelInPlace($0, shDegree: 4) }
            sh.withUnsafeMutableBufferPointer { inv.convertSHChannelInPlace($0, shDegree: 4) }
            for k in 0..<24 {
                XCTAssertEqual(sh[k], testSH[k], accuracy: 1e-5, "SH coeff \(k) round-trip failed for \(target)")
            }
        }
    }

    // MARK: - 4. Legacy v2 / v3 Gzip, Adobe Coordinate Extension, Skippable Frame & SH4 Clamping

    func testSPZLegacyV2V3ExtensionsSkippableFramesAndSH4Clamp() throws {
        let sample = makeSyntheticCloud(count: 128, shDegree: .sh2, seed: 777)

        // Legacy v2 (Gzip + 3-byte first-three rotation)
        let v2Data = try SPZCodec.encode(sample, options: SPZEncodeOptions(version: 2))
        XCTAssertEqual(v2Data[0], 0x1F)
        XCTAssertEqual(v2Data[1], 0x8B)
        let v2Header = try SPZCodec.inspectHeader(from: v2Data)
        XCTAssertEqual(v2Header.version, 2)
        XCTAssertFalse(v2Header.usesQuaternionSmallestThree)
        let v2Decoded = try SPZCodec.decode(v2Data)
        XCTAssertEqual(v2Decoded.count, sample.count)
        for i in 0..<sample.count {
            XCTAssertLessThan(simd_reduce_max(simd_abs(sample[i].position - v2Decoded[i].position)), 1e-3)
            // Legacy v2 first-three stores (x,y,z) as 8-bit and derives w = sqrt(1 - |xyz|^2):
            // each xyz component is within 0.5/127.5, while angles near w ≈ 0 amplify sqrt error (the reason v3 added smallest-three).
            var qa = simd_normalize(sample[i].rotation.vector)
            var qb = simd_normalize(v2Decoded[i].rotation.vector)
            if qa.w < 0 { qa = -qa }
            if qb.w < 0 { qb = -qb }
            XCTAssertLessThanOrEqual(abs(qa.x - qb.x), (1.0 / 127.5) + 1e-3)
            XCTAssertLessThanOrEqual(abs(qa.y - qb.y), (1.0 / 127.5) + 1e-3)
            XCTAssertLessThanOrEqual(abs(qa.z - qb.z), (1.0 / 127.5) + 1e-3)
            if qa.w >= 0.25 {
                XCTAssertLessThan(quaternionAngleDegrees(sample[i].rotation, v2Decoded[i].rotation), 2.5)
            } else {
                XCTAssertLessThan(quaternionAngleDegrees(sample[i].rotation, v2Decoded[i].rotation), 13.0)
            }
        }

        // Legacy v3 (Gzip + 4-byte smallest-three rotation)
        let v3Data = try SPZCodec.encode(sample, options: SPZEncodeOptions(version: 3))
        let v3Header = try SPZCodec.inspectHeader(from: v3Data)
        XCTAssertEqual(v3Header.version, 3)
        XCTAssertTrue(v3Header.usesQuaternionSmallestThree)
        let v3Decoded = try SPZCodec.decode(v3Data)
        XCTAssertEqual(v3Decoded.count, sample.count)
        for i in 0..<sample.count {
            XCTAssertLessThan(quaternionAngleDegrees(sample[i].rotation, v3Decoded[i].rotation), 0.5)
        }

        // SPZ v4 with Adobe coordinate system extension (RDF stored directly) + unknown TLV + skippable extension frame
        let rdfPoints = makeSyntheticCloud(count: 16, shDegree: .sh0, seed: 888)
        let baseNoFlip = try SPZCodec.encode(
            rdfPoints,
            options: SPZEncodeOptions(version: 4, sourceCoordinateSystem: .rub) // identity encode so stored coords == rdfPoints
        )
        // Build extension zone: [unknown TLV 12B][SPZ_ADOBE_coordinate_system = RDF (6), 12B] = 24 bytes
        var extZone = Data()
        func appendU32(_ v: UInt32, to d: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        appendU32(0x1234_0001, to: &extZone)
        appendU32(4, to: &extZone)
        appendU32(0xDEAD_BEEF, to: &extZone)
        appendU32(SPZConstants.adobeCoordinateSystemExtensionType, to: &extZone)
        appendU32(4, to: &extZone)
        appendU32(SplatCoordinateSystem.rdf.rawValue, to: &extZone)

        // Append RFC 8878 skippable extension frame (magic 0x184D2A53) to the last stream
        var skippable = Data()
        appendU32(0x184D_2A53, to: &skippable)
        appendU32(8, to: &skippable)
        skippable.append(Data([1, 2, 3, 4, 5, 6, 7, 8]))

        var headerBytes = Data(baseNoFlip[0..<32])
        headerBytes[14] |= SPZConstants.flagHasExtensions
        let newTocOffset = UInt32(32 + extZone.count).littleEndian
        withUnsafeBytes(of: newTocOffset) { raw in
            headerBytes.replaceSubrange(16..<20, with: raw)
        }
        // Patch last stream's compressedSize in TOC to include skippable frame
        var tocBytes = Data(baseNoFlip[32..<(32 + 5 * 16)])
        let lastEntryOffset = 4 * 16
        let origCompSize = tocBytes[lastEntryOffset..<(lastEntryOffset + 8)].withUnsafeBytes {
            $0.loadUnaligned(as: UInt64.self).littleEndian
        }
        let patchedCompSize = (origCompSize + UInt64(skippable.count)).littleEndian
        withUnsafeBytes(of: patchedCompSize) { raw in
            tocBytes.replaceSubrange(lastEntryOffset..<(lastEntryOffset + 8), with: raw)
        }
        let streamPayload = baseNoFlip[(32 + 5 * 16)...]
        let extendedV4 = headerBytes + extZone + tocBytes + streamPayload + skippable

        let extHeader = try SPZCodec.inspectHeader(from: extendedV4)
        XCTAssertTrue(extHeader.hasExtensions)
        XCTAssertEqual(extHeader.storageCoordinateSystem, .rdf)
        XCTAssertEqual(extHeader.tocByteOffset, 32 + extZone.count)

        let extDecoded = try SPZCodec.decode(extendedV4, options: SPZDecodeOptions(targetCoordinateSystem: .rdf))
        XCTAssertEqual(extDecoded.count, rdfPoints.count)
        for i in 0..<rdfPoints.count {
            XCTAssertLessThan(simd_reduce_max(simd_abs(rdfPoints[i].position - extDecoded[i].position)), 1e-3)
        }

        // Synthetic SH degree 4 v4 file should decode cleanly and clamp safely to SH3
        let sh4Data = try makeSyntheticSH4v4Binary(numPoints: 8)
        let sh4Header = try SPZCodec.inspectHeader(from: sh4Data)
        XCTAssertEqual(sh4Header.shDegree, 4)
        let sh4Decoded = try SPZCodec.decode(sh4Data)
        XCTAssertEqual(sh4Decoded.count, 8)
        XCTAssertEqual(sh4Decoded[0].color.shDegree, .sh3)
        XCTAssertEqual(sh4Decoded[0].color.asSphericalHarmonicFloat.count, 16)
    }

    private func makeSyntheticSH4v4Binary(numPoints: Int) throws -> Data {
        let positions = Data(count: numPoints * 9)
        let alphas = Data(repeating: 200, count: numPoints)
        let colors = Data(repeating: 128, count: numPoints * 3)
        let scales = Data(repeating: 128, count: numPoints * 3)
        let rotations = Data(repeating: 0, count: numPoints * 4)
        let sh = Data(repeating: 128, count: numPoints * 24 * 3) // degree 4 = 24 coeffs × 3 RGB

        let streams = [positions, alphas, colors, scales, rotations, sh]
        let compressed = try streams.map { try SPZCompression.compressZstd($0, level: 3) }

        var out = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
        func appendU64(_ v: UInt64) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
        appendU32(SPZConstants.magic)
        appendU32(4)
        appendU32(UInt32(numPoints))
        out.append(4)  // shDegree = 4
        out.append(12) // fractionalBits
        out.append(0)  // flags
        out.append(6)  // numStreams
        appendU32(32)  // tocByteOffset
        out.append(contentsOf: [UInt8](repeating: 0, count: 12))
        for i in 0..<streams.count {
            appendU64(UInt64(compressed[i].count))
            appendU64(UInt64(streams[i].count))
        }
        for c in compressed { out.append(c) }
        return out
    }

    // MARK: - 5. FastSPZLoader, AutodetectSceneReader & SplatFileFormat Parity

    func testFastSPZLoaderMatchesAutodetectSceneReaderOnMetalDevice() async throws {
        let points = makeSyntheticCloud(count: 512, shDegree: .sh3, seed: 2026_0512)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplatStereoSPZTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let spzURL = tmpDir.appendingPathComponent("scene.spz")
        try SPZSceneWriter.write(points, to: spzURL)

        XCTAssertEqual(SplatFileFormat(for: spzURL), .spz)

        let reader = try AutodetectSceneReader(spzURL)
        let readPoints = try await reader.readAll()
        XCTAssertEqual(readPoints.count, points.count)

        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let fast = try XCTUnwrap(try FastSPZLoader.tryFastLoad(from: spzURL, device: device))
        XCTAssertEqual(fast.chunk.splatCount, readPoints.count)
        XCTAssertEqual(fast.chunk.shDegree, .sh3)
        XCTAssertNotNil(fast.chunk.shCoefficients)

        // Compare EncodedSplatPoint and bounding box against SplatPoint-based path
        var expectedBBox = MetalBoundingBox()
        for i in 0..<readPoints.count {
            expectedBBox.expand(by: readPoints[i].position)
            let p = readPoints[i]
            let encoded = fast.chunk.splats.values[i]
            XCTAssertEqual(encoded.position.x, p.position.x, accuracy: 1e-5)
            XCTAssertEqual(encoded.position.y, p.position.y, accuracy: 1e-5)
            XCTAssertEqual(encoded.position.z, p.position.z, accuracy: 1e-5)
            XCTAssertEqual(Float(encoded.colorSH0.a), p.opacity.asLinearFloat, accuracy: 1e-2)
        }
        XCTAssertEqual(fast.boundingBox.minPoint.x, expectedBBox.minPoint.x, accuracy: 1e-5)
        XCTAssertEqual(fast.boundingBox.maxPoint.z, expectedBBox.maxPoint.z, accuracy: 1e-5)

        // Non-.spz URLs must return nil from tryFastLoad
        let plyURL = tmpDir.appendingPathComponent("other.ply")
        XCTAssertNil(try FastSPZLoader.tryFastLoad(from: plyURL, device: device))
    }

    // MARK: - 6. Corrupt / Malicious Input Rejection

    func testSPZRejectsInvalidHeadersTruncatedStreamsAndBadOptions() throws {
        // Empty input & wrong magic
        XCTAssertThrowsError(try SPZCodec.decode(Data())) { err in
            XCTAssertEqual(err as? SPZError, .invalidMagic)
        }
        XCTAssertThrowsError(try SPZCodec.decode(Data("NOT_SPZ_DATA".utf8))) { err in
            XCTAssertEqual(err as? SPZError, .invalidMagic)
        }

        // Empty point cloud encode & bad quantization bits
        XCTAssertThrowsError(try SPZCodec.encode([])) { err in
            XCTAssertEqual(err as? SPZError, .emptyPointCloud)
        }
        let onePoint = makeSyntheticCloud(count: 1, shDegree: .sh0, seed: 1)
        XCTAssertThrowsError(try SPZCodec.encode(onePoint, options: SPZEncodeOptions(sh1Bits: 0))) { err in
            XCTAssertEqual(err as? SPZError, .invalidQuantizationBits(sh1Bits: 0, shRestBits: 4))
        }
        XCTAssertThrowsError(try SPZCodec.encode(onePoint, options: SPZEncodeOptions(shRestBits: 9))) { err in
            XCTAssertEqual(err as? SPZError, .invalidQuantizationBits(sh1Bits: 5, shRestBits: 9))
        }

        let validV4 = try SPZCodec.encode(makeSyntheticCloud(count: 16, shDegree: .sh0, seed: 42))

        // Truncated header (< 32 bytes)
        XCTAssertThrowsError(try SPZCodec.decode(validV4.prefix(20)))

        // Unsupported version (v99, v0)
        for badVer: UInt32 in [0, 3, 5, 99] {
            var mutated = validV4
            var le = badVer.littleEndian
            withUnsafeBytes(of: &le) { mutated.replaceSubrange(4..<8, with: $0) }
            XCTAssertThrowsError(try SPZCodec.decode(mutated)) { err in
                XCTAssertEqual(err as? SPZError, .unsupportedVersion(badVer))
            }
        }

        // Invalid SH degree (5)
        do {
            var mutated = validV4
            mutated[12] = 5
            XCTAssertThrowsError(try SPZCodec.decode(mutated)) { err in
                XCTAssertEqual(err as? SPZError, .unsupportedSHDegree(5))
            }
        }

        // Invalid fractionalBits (> 24)
        do {
            var mutated = validV4
            mutated[13] = 25
            XCTAssertThrowsError(try SPZCodec.decode(mutated))
        }

        // Zero point count & ZSTD-bomb point count
        for badCount: UInt32 in [0, 10_000_000] {
            var mutated = validV4
            var le = badCount.littleEndian
            withUnsafeBytes(of: &le) { mutated.replaceSubrange(8..<12, with: $0) }
            XCTAssertThrowsError(try SPZCodec.decode(mutated)) { err in
                XCTAssertEqual(err as? SPZError, .invalidPointCount(badCount))
            }
        }

        // Invalid tocByteOffset (< 32 or > fileSize)
        for badOffset: UInt32 in [16, UInt32(validV4.count + 10)] {
            var mutated = validV4
            var le = badOffset.littleEndian
            withUnsafeBytes(of: &le) { mutated.replaceSubrange(16..<20, with: $0) }
            XCTAssertThrowsError(try SPZCodec.decode(mutated))
        }

        // Stream count mismatch
        do {
            var mutated = validV4
            mutated[15] = 4
            XCTAssertThrowsError(try SPZCodec.decode(mutated)) { err in
                XCTAssertEqual(err as? SPZError, .streamCountMismatch(expected: 5, actual: 4))
            }
        }

        // Truncated ZSTD stream tail
        XCTAssertThrowsError(try SPZCodec.decode(validV4.prefix(validV4.count - 5)))

        // Truncated Gzip legacy stream
        let validV3 = try SPZCodec.encode(makeSyntheticCloud(count: 16, shDegree: .sh0, seed: 42), options: SPZEncodeOptions(version: 3))
        XCTAssertThrowsError(try SPZCodec.decode(validV3.prefix(validV3.count - 6)))
    }
}
