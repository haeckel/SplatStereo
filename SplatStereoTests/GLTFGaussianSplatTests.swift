import Foundation
import Metal
import simd
import XCTest
@testable import SplatStereo

final class GLTFGaussianSplatTests: XCTestCase {

    // MARK: - Deterministic Helpers (SplitMix64)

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
        let floatsPerVertex = 14 + shDegree.extraCoefficientCount * 3
        let approxHeaderBytes = 320 + shDegree.extraCoefficientCount * 3 * 24
        return approxHeaderBytes + pointCount * floatsPerVertex * 4
    }

    private func parseGLBJSONObject(_ glbData: Data) throws -> [String: Any] {
        // Verify 12-byte GLB header + chunk alignment + padding bytes
        XCTAssertGreaterThanOrEqual(glbData.count, 20)
        XCTAssertEqual(glbData.count % 4, 0, "Total GLB byte count must be 4-byte aligned")
        XCTAssertEqual(GLBContainer.readUInt32LE(glbData, at: 0), GLTFGaussianSplatConstants.glbMagic)
        XCTAssertEqual(GLBContainer.readUInt32LE(glbData, at: 4), 2)
        XCTAssertEqual(Int(GLBContainer.readUInt32LE(glbData, at: 8)), glbData.count)

        let jsonChunkLen = Int(GLBContainer.readUInt32LE(glbData, at: 12))
        let jsonChunkType = GLBContainer.readUInt32LE(glbData, at: 16)
        XCTAssertEqual(jsonChunkType, GLTFGaussianSplatConstants.chunkTypeJSON)
        XCTAssertEqual(jsonChunkLen % 4, 0, "JSON chunk length must be 4-byte aligned")

        let jsonSlice = glbData.subdata(in: 20..<(20 + jsonChunkLen))
        // Any trailing padding bytes after '}' in JSON chunk must be ASCII space 0x20
        if let lastBrace = jsonSlice.lastIndex(of: UInt8(ascii: "}")) {
            for idx in (lastBrace + 1)..<jsonSlice.count {
                XCTAssertEqual(jsonSlice[idx], 0x20, "JSON chunk padding byte must be 0x20")
            }
        }

        let binHeaderOffset = 20 + jsonChunkLen
        if binHeaderOffset < glbData.count {
            let binChunkLen = Int(GLBContainer.readUInt32LE(glbData, at: binHeaderOffset))
            let binChunkType = GLBContainer.readUInt32LE(glbData, at: binHeaderOffset + 4)
            XCTAssertEqual(binChunkType, GLTFGaussianSplatConstants.chunkTypeBIN)
            XCTAssertEqual(binChunkLen % 4, 0, "BIN chunk length must be 4-byte aligned")
            XCTAssertEqual(binHeaderOffset + 8 + binChunkLen, glbData.count)

            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: jsonSlice) as? [String: Any])
            if let buffers = obj["buffers"] as? [[String: Any]],
               let declaredBinLen = buffers.first?["byteLength"] as? Int {
                XCTAssertLessThanOrEqual(declaredBinLen, binChunkLen)
                XCTAssertLessThan(binChunkLen - declaredBinLen, 4)
                let binDataStart = binHeaderOffset + 8
                for padIdx in declaredBinLen..<binChunkLen {
                    XCTAssertEqual(glbData[binDataStart + padIdx], 0x00, "BIN chunk padding byte must be 0x00")
                }
            }
            return obj
        }

        return try XCTUnwrap(JSONSerialization.jsonObject(with: jsonSlice) as? [String: Any])
    }

    private func dumpOptionalValidationGLB(_ data: Data, filename: String) {
        guard let dir = ProcessInfo.processInfo.environment["SPLATSTEREO_DUMP_GLB_DIR"], !dir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try? data.write(to: dirURL.appendingPathComponent(filename), options: .atomic)
    }

    // MARK: - 1. Uncompressed KHR_gaussian_splatting GLB (10,000 pts SH0 & SH3)

    func testUncompressedGLBSH0AndSH3RoundTripAndStructure() throws {
        let count = 10_000

        for degree in [SHDegree.sh0, SHDegree.sh3] {
            let seed: UInt64 = (degree == .sh0) ? 2026_1001 : 2026_1003
            let input = makeSyntheticCloud(count: count, shDegree: degree, seed: seed)

            let opts = GLTFGaussianSplatWriteOptions(compression: .uncompressed)
            let glbData = try GLTFGaussianSplatWriter.encodeGLB(input, options: opts)
            if degree == .sh3 {
                dumpOptionalValidationGLB(glbData, filename: "uncompressed_sh3_10k.glb")
            } else {
                dumpOptionalValidationGLB(glbData, filename: "uncompressed_sh0_10k.glb")
            }

            // Validate container, padding, JSON structure, extensionsUsed/Required, POSITION min/max
            let jsonObj = try parseGLBJSONObject(glbData)
            let asset = try XCTUnwrap(jsonObj["asset"] as? [String: Any])
            XCTAssertEqual(asset["version"] as? String, "2.0")
            XCTAssertEqual(asset["generator"] as? String, "SplatStereo")

            let extUsed = try XCTUnwrap(jsonObj["extensionsUsed"] as? [String])
            XCTAssertEqual(extUsed, [GLTFGaussianSplatConstants.baseExtensionName])
            XCTAssertNil(jsonObj["extensionsRequired"], "Uncompressed KHR_gaussian_splatting does not require extensionsRequired")

            let meshes = try XCTUnwrap(jsonObj["meshes"] as? [[String: Any]])
            let prims = try XCTUnwrap(meshes.first?["primitives"] as? [[String: Any]])
            let prim = try XCTUnwrap(prims.first)
            XCTAssertEqual(prim["mode"] as? Int, 0)

            let primExts = try XCTUnwrap(prim["extensions"] as? [String: Any])
            let khr = try XCTUnwrap(primExts[GLTFGaussianSplatConstants.baseExtensionName] as? [String: Any])
            XCTAssertEqual(khr["kernel"] as? String, "ellipse")
            XCTAssertEqual(khr["colorSpace"] as? String, "srgb_rec709_display")
            XCTAssertEqual(khr["projection"] as? String, "perspective")
            XCTAssertEqual(khr["sortingMethod"] as? String, "cameraDistance")

            // Verify POSITION accessor min/max match actual glTF (LUF) coordinates
            let attrs = try XCTUnwrap(prim["attributes"] as? [String: Int])
            let posIdx = try XCTUnwrap(attrs["POSITION"])
            let accessors = try XCTUnwrap(jsonObj["accessors"] as? [[String: Any]])
            let posAcc = accessors[posIdx]
            let jsonMin = try XCTUnwrap(posAcc["min"] as? [Double])
            let jsonMax = try XCTUnwrap(posAcc["max"] as? [Double])
            XCTAssertEqual(jsonMin.count, 3)
            XCTAssertEqual(jsonMax.count, 3)

            let toLUF = SplatCoordinateConverter(from: .rdf, to: .luf)
            var expectedMin = SIMD3<Float>(repeating: .infinity)
            var expectedMax = SIMD3<Float>(repeating: -.infinity)
            for pt in input {
                let p = toLUF.convertPosition(pt.position)
                expectedMin = simd_min(expectedMin, p)
                expectedMax = simd_max(expectedMax, p)
            }
            for c in 0..<3 {
                XCTAssertEqual(Float(jsonMin[c]), expectedMin[c], accuracy: 1e-6)
                XCTAssertEqual(Float(jsonMax[c]), expectedMax[c], accuracy: 1e-6)
            }

            // Inspect metadata
            let meta = try GLTFGaussianSplatReader.inspectMetadata(glbData)
            XCTAssertEqual(meta.assetVersion, "2.0")
            XCTAssertEqual(meta.kernel, "ellipse")
            XCTAssertEqual(meta.colorSpace, "srgb_rec709_display")
            XCTAssertNil(meta.spzCompressionExtension)
            XCTAssertEqual(meta.pointCount, count)
            XCTAssertEqual(meta.shDegree, Int(degree.rawValue))

            // Decode back to RDF and verify tight float32 precision
            let decoded = try GLTFGaussianSplatReader.decode(glbData)
            XCTAssertEqual(decoded.count, count)

            var maxPosErr: Float = 0
            var maxScaleErr: Float = 0
            var maxAlphaErr: Float = 0
            var maxRotErrDeg: Float = 0
            var maxSH0Err: Float = 0
            var maxSHRestErr: Float = 0

            for i in 0..<count {
                let a = input[i]
                let b = decoded[i]
                maxPosErr = max(maxPosErr, simd_reduce_max(simd_abs(a.position - b.position)))
                maxScaleErr = max(maxScaleErr, simd_reduce_max(simd_abs(a.scale.asLinearFloat - b.scale.asLinearFloat)))
                maxAlphaErr = max(maxAlphaErr, abs(a.opacity.asLinearFloat - b.opacity.asLinearFloat))
                maxRotErrDeg = max(maxRotErrDeg, quaternionAngleDegrees(a.rotation, b.rotation))

                let aSH = a.color.asSphericalHarmonicFloat
                let bSH = b.color.asSphericalHarmonicFloat
                XCTAssertEqual(bSH.count, aSH.count)
                maxSH0Err = max(maxSH0Err, simd_reduce_max(simd_abs(aSH[0] - bSH[0])))
                if aSH.count > 1 {
                    for k in 1..<aSH.count {
                        maxSHRestErr = max(maxSHRestErr, simd_reduce_max(simd_abs(aSH[k] - bSH[k])))
                    }
                }
            }

            XCTAssertLessThan(maxPosErr, 1e-5, "Uncompressed GLB position error too large: \(maxPosErr)")
            XCTAssertLessThan(maxScaleErr, 1e-5, "Uncompressed GLB linear scale error too large: \(maxScaleErr)")
            XCTAssertLessThan(maxAlphaErr, 1e-5, "Uncompressed GLB opacity error too large: \(maxAlphaErr)")
            XCTAssertLessThan(maxRotErrDeg, 0.01, "Uncompressed GLB rotation error too large: \(maxRotErrDeg)")
            XCTAssertLessThan(maxSH0Err, 1e-5, "Uncompressed GLB SH0 error too large: \(maxSH0Err)")
            XCTAssertLessThan(maxSHRestErr, 1e-5, "Uncompressed GLB higher SH error too large: \(maxSHRestErr)")

            let plyBytes = standardBinaryPLYByteCount(pointCount: count, shDegree: degree)
            print(String(
                format: "[GLTF-Metrics] Uncompressed SH%d 10k: PLY=%d B -> GLB=%d B | maxPos=%.2e maxScale=%.2e maxAlpha=%.2e maxRot=%.5fdeg maxSH0=%.2e maxSHRest=%.2e",
                degree.rawValue, plyBytes, glbData.count, maxPosErr, maxScaleErr, maxAlphaErr, maxRotErrDeg, maxSH0Err, maxSHRestErr
            ))
        }
    }

    // MARK: - 2. SPZ-Compressed GLB (v4 default, v2/v3, spz_2 & spz flavors, RUB option)

    func testSPZCompressedGLBSH0AndSH3RoundTripCompressionAndCompatibility() throws {
        let count = 10_000

        for degree in [SHDegree.sh0, SHDegree.sh3] {
            let seed: UInt64 = (degree == .sh0) ? 2026_2001 : 2026_2003
            let input = makeSyntheticCloud(count: count, shDegree: degree, seed: seed)

            // Default options: SPZ v4 + KHR_gaussian_splatting_compression_spz_2 + LUF
            let glbData = try GLTFGaussianSplatWriter.encodeGLB(input)
            if degree == .sh3 {
                dumpOptionalValidationGLB(glbData, filename: "spz_v4_sh3_10k.glb")
            } else {
                dumpOptionalValidationGLB(glbData, filename: "spz_v4_sh0_10k.glb")
            }

            let jsonObj = try parseGLBJSONObject(glbData)
            let extUsed = try XCTUnwrap(jsonObj["extensionsUsed"] as? [String])
            let extReq = try XCTUnwrap(jsonObj["extensionsRequired"] as? [String])
            XCTAssertEqual(extUsed, ["KHR_gaussian_splatting", "KHR_gaussian_splatting_compression_spz_2"])
            XCTAssertEqual(extReq, ["KHR_gaussian_splatting", "KHR_gaussian_splatting_compression_spz_2"])

            let meshes = try XCTUnwrap(jsonObj["meshes"] as? [[String: Any]])
            let prim = try XCTUnwrap((meshes.first?["primitives"] as? [[String: Any]])?.first)
            let khr = try XCTUnwrap((prim["extensions"] as? [String: Any])?["KHR_gaussian_splatting"] as? [String: Any])
            let subExts = try XCTUnwrap(khr["extensions"] as? [String: Any])
            let spzExt = try XCTUnwrap(subExts["KHR_gaussian_splatting_compression_spz_2"] as? [String: Any])
            XCTAssertEqual(spzExt["bufferView"] as? Int, 0)

            // Placeholder accessors must NOT carry `bufferView`
            let accessors = try XCTUnwrap(jsonObj["accessors"] as? [[String: Any]])
            for acc in accessors {
                XCTAssertNil(acc["bufferView"], "SPZ-compressed placeholder accessor must omit bufferView")
                XCTAssertEqual(acc["count"] as? Int, count)
            }

            // Size reduction vs binary PLY (~75% for SH0 with ~1.1 KB GLB JSON overhead; >= 90% for SH3)
            let plyBytes = standardBinaryPLYByteCount(pointCount: count, shDegree: degree)
            let reduction = 1.0 - Double(glbData.count) / Double(plyBytes)
            let minExpectedReduction = (degree == .sh3) ? 0.90 : 0.74
            XCTAssertGreaterThanOrEqual(
                reduction,
                minExpectedReduction,
                "SPZ-compressed GLB SH\(degree.rawValue) (\(glbData.count) B) should reduce >=\(Int(minExpectedReduction * 100))% vs PLY (\(plyBytes) B); got \(String(format: "%.1f%%", reduction * 100))"
            )
            // Verify GLB container + JSON overhead over raw SPZ buffer is minimal (< 4 KB)
            let rawSPZBytes = try XCTUnwrap(((jsonObj["buffers"] as? [[String: Any]])?.first)?["byteLength"] as? Int)
            XCTAssertLessThan(glbData.count - rawSPZBytes, 4096, "GLB container overhead over raw SPZ should be < 4 KB")

            let meta = try GLTFGaussianSplatReader.inspectMetadata(glbData)
            XCTAssertEqual(meta.spzCompressionExtension, GLTFGaussianSplatConstants.spz2ExtensionName)
            XCTAssertEqual(meta.pointCount, count)
            XCTAssertEqual(meta.shDegree, Int(degree.rawValue))

            // Decode back to RDF and verify SPZ quantization bounds + exact POSITION min/max match
            let decoded = try GLTFGaussianSplatReader.decode(glbData)
            XCTAssertEqual(decoded.count, count)

            let posAcc = accessors[try XCTUnwrap((prim["attributes"] as? [String: Int])?["POSITION"])]
            let jsonMin = try XCTUnwrap(posAcc["min"] as? [Double])
            let jsonMax = try XCTUnwrap(posAcc["max"] as? [Double])
            let toLUF = SplatCoordinateConverter(from: .rdf, to: .luf)
            var decodedMinLUF = SIMD3<Float>(repeating: .infinity)
            var decodedMaxLUF = SIMD3<Float>(repeating: -.infinity)

            var maxPosErr: Float = 0
            var maxAlphaErr: Float = 0
            var maxScaleErr: Float = 0
            var maxRotErrDeg: Float = 0
            var maxColorErr: Float = 0
            var maxSH1Err: Float = 0
            var maxSHRestErr: Float = 0

            for i in 0..<count {
                let a = input[i]
                let b = decoded[i]

                let pLUF = toLUF.convertPosition(b.position)
                decodedMinLUF = simd_min(decodedMinLUF, pLUF)
                decodedMaxLUF = simd_max(decodedMaxLUF, pLUF)

                maxPosErr = max(maxPosErr, simd_reduce_max(simd_abs(a.position - b.position)))
                maxAlphaErr = max(maxAlphaErr, abs(a.opacity.asLinearFloat - b.opacity.asLinearFloat))
                maxScaleErr = max(maxScaleErr, simd_reduce_max(simd_abs(a.scale.asExponent - b.scale.asExponent)))
                maxRotErrDeg = max(maxRotErrDeg, quaternionAngleDegrees(a.rotation, b.rotation))
                maxColorErr = max(maxColorErr, simd_reduce_max(simd_abs(a.color.asSRGBFloat - b.color.asSRGBFloat)))

                if degree == .sh3 && i % 5 == 0 {
                    let aSH = a.color.asSphericalHarmonicFloat
                    let bSH = b.color.asSphericalHarmonicFloat
                    for k in 1...3 {
                        maxSH1Err = max(maxSH1Err, simd_reduce_max(simd_abs(aSH[k] - bSH[k])))
                    }
                    for k in 4...15 {
                        maxSHRestErr = max(maxSHRestErr, simd_reduce_max(simd_abs(aSH[k] - bSH[k])))
                    }
                }
            }

            for c in 0..<3 {
                XCTAssertEqual(Float(jsonMin[c]), decodedMinLUF[c], accuracy: 1e-6, "POSITION.min must match decompressed SPZ bounds")
                XCTAssertEqual(Float(jsonMax[c]), decodedMaxLUF[c], accuracy: 1e-6, "POSITION.max must match decompressed SPZ bounds")
            }

            XCTAssertLessThan(maxPosErr, 1e-3)
            XCTAssertLessThanOrEqual(maxAlphaErr, (1.0 / 255.0) + 1e-3)
            XCTAssertLessThanOrEqual(maxScaleErr, (1.0 / 16.0) + 1e-3)
            XCTAssertLessThan(maxRotErrDeg, 0.5)
            XCTAssertLessThanOrEqual(maxColorErr, 0.02)
            if degree == .sh3 {
                XCTAssertLessThanOrEqual(maxSH1Err, (4.5 / 128.0) + 1e-4)
                XCTAssertLessThanOrEqual(maxSHRestErr, (8.5 / 128.0) + 1e-4)
            }

            print(String(
                format: "[GLTF-Metrics] SPZ-v4 GLB SH%d 10k: PLY=%d B -> GLB=%d B (%.1f%% reduction) | maxPos=%.6fm maxAlpha=%.5f maxScale=%.5f maxRot=%.4fdeg maxColor=%.5f maxSH1=%.5f maxSHRest=%.5f",
                degree.rawValue, plyBytes, glbData.count, reduction * 100.0, maxPosErr, maxAlphaErr, maxScaleErr, maxRotErrDeg, maxColorErr, maxSH1Err, maxSHRestErr
            ))
        }

        // Verify v2 / v3 + unversioned `KHR_gaussian_splatting_compression_spz` + RUB coordinate option + legacy direct placement
        let sample = makeSyntheticCloud(count: 64, shDegree: .sh1, seed: 2026_2099)

        for (ver, flavor) in [(UInt32(2), GLTFSPZExtensionFlavor.spz2), (UInt32(3), GLTFSPZExtensionFlavor.spz)] {
            let data = try GLTFGaussianSplatWriter.encodeGLB(
                sample,
                options: GLTFGaussianSplatWriteOptions(compression: .spz(version: ver, flavor: flavor))
            )
            let meta = try GLTFGaussianSplatReader.inspectMetadata(data)
            XCTAssertEqual(meta.spzCompressionExtension, flavor.rawValue)
            let restored = try GLTFGaussianSplatReader.decode(data)
            XCTAssertEqual(restored.count, sample.count)
            for i in 0..<sample.count {
                XCTAssertLessThan(simd_reduce_max(simd_abs(sample[i].position - restored[i].position)), 1e-3)
            }
        }

        // RUB coordinate convention round-trip (both uncompressed & SPZ-compressed)
        let rubUncomp = try GLTFGaussianSplatWriter.encodeGLB(
            sample,
            options: GLTFGaussianSplatWriteOptions(compression: .uncompressed, gltfCoordinateConvention: .rub)
        )
        let rubUncompDecoded = try GLTFGaussianSplatReader.decode(
            rubUncomp,
            options: GLTFGaussianSplatReadOptions(targetCoordinateSystem: .rdf, gltfCoordinateConvention: .rub)
        )
        for i in 0..<sample.count {
            XCTAssertLessThan(simd_reduce_max(simd_abs(sample[i].position - rubUncompDecoded[i].position)), 1e-5)
            XCTAssertLessThan(quaternionAngleDegrees(sample[i].rotation, rubUncompDecoded[i].rotation), 0.01)
        }

        // Legacy direct placement under `primitive.extensions.KHR_gaussian_splatting_compression_spz_2` with COLOR_0 placeholder
        let spzV3 = try SPZCodec.encode(sample, options: SPZEncodeOptions(version: 3))
        let legacyJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "extensionsUsed": ["KHR_gaussian_splatting_compression_spz_2"],
            "extensionsRequired": ["KHR_gaussian_splatting_compression_spz_2"],
            "meshes": [[
                "primitives": [[
                    "mode": 0,
                    "attributes": [
                        "POSITION": 0,
                        "COLOR_0": 1
                    ],
                    "extensions": [
                        "KHR_gaussian_splatting_compression_spz_2": ["bufferView": 0]
                    ]
                ]]
            ]],
            "accessors": [
                ["componentType": 5126, "count": sample.count, "type": "VEC3"],
                ["componentType": 5121, "normalized": true, "count": sample.count, "type": "VEC4"]
            ],
            "bufferViews": [["buffer": 0, "byteOffset": 0, "byteLength": spzV3.count]],
            "buffers": [["byteLength": spzV3.count]]
        ]
        let legacyGLB = GLBContainer.pack(
            jsonData: try JSONSerialization.data(withJSONObject: legacyJSON),
            binData: spzV3
        )
        let legacyDecoded = try GLTFGaussianSplatReader.decode(legacyGLB)
        XCTAssertEqual(legacyDecoded.count, sample.count)
        XCTAssertLessThan(simd_reduce_max(simd_abs(sample[0].position - legacyDecoded[0].position)), 1e-3)
    }

    // MARK: - 3. Fast Metal Load Parity & AutodetectSceneReader Magic Detection

    func testFastLoadParityAndAutodetectMagicSniffing() async throws {
        let points = makeSyntheticCloud(count: 256, shDegree: .sh3, seed: 2026_3001)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplatStereoGLTFTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let spzGLBURL = tmpDir.appendingPathComponent("compressed.glb")
        try GLTFGaussianSplatWriter.writeGLB(points, to: spzGLBURL)

        let uncompGLBURL = tmpDir.appendingPathComponent("uncompressed.glb")
        try GLTFGaussianSplatWriter.writeGLB(
            points,
            to: uncompGLBURL,
            options: GLTFGaussianSplatWriteOptions(compression: .uncompressed)
        )

        XCTAssertEqual(SplatFileFormat(for: spzGLBURL), .glb)
        XCTAssertEqual(SplatFileFormat(for: tmpDir.appendingPathComponent("scene.gltf")), .gltf)

        // Compare AutodetectSceneReader vs GLTFGaussianSplatReader.tryFastLoad on real Metal device
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let fast = try XCTUnwrap(try GLTFGaussianSplatReader.tryFastLoad(from: spzGLBURL, device: device))
        let genericPoints = try await AutodetectSceneReader(spzGLBURL).readAll()
        XCTAssertEqual(fast.chunk.splatCount, genericPoints.count)
        XCTAssertEqual(fast.chunk.shDegree, .sh3)
        XCTAssertNotNil(fast.chunk.shCoefficients)

        var expectedBBox = MetalBoundingBox()
        for i in 0..<genericPoints.count {
            let p = genericPoints[i]
            expectedBBox.expand(by: p.position)
            let enc = fast.chunk.splats.values[i]
            XCTAssertEqual(enc.position.x, p.position.x, accuracy: 1e-5)
            XCTAssertEqual(enc.position.y, p.position.y, accuracy: 1e-5)
            XCTAssertEqual(enc.position.z, p.position.z, accuracy: 1e-5)
            XCTAssertEqual(Float(enc.colorSH0.a), p.opacity.asLinearFloat, accuracy: 1e-2)
        }
        XCTAssertEqual(fast.boundingBox.minPoint.x, expectedBBox.minPoint.x, accuracy: 1e-5)
        XCTAssertEqual(fast.boundingBox.maxPoint.z, expectedBBox.maxPoint.z, accuracy: 1e-5)

        // Uncompressed GLB skips SPZ fast path (returns nil) and succeeds via AutodetectSceneReader
        XCTAssertNil(try GLTFGaussianSplatReader.tryFastLoad(from: uncompGLBURL, device: device))
        let uncompRead = try await AutodetectSceneReader(uncompGLBURL).readAll()
        XCTAssertEqual(uncompRead.count, points.count)

        // Extensionless GLB & SPZ files must be auto-detected by magic bytes
        let noExtGLB = tmpDir.appendingPathComponent("mystery_glb_payload")
        try FileManager.default.copyItem(at: spzGLBURL, to: noExtGLB)
        XCTAssertNil(SplatFileFormat(for: noExtGLB))
        let sniffedGLB = try await AutodetectSceneReader(noExtGLB).readAll()
        XCTAssertEqual(sniffedGLB.count, points.count)

        let noExtSPZ = tmpDir.appendingPathComponent("mystery_spz_payload")
        try SPZSceneWriter.write(points, to: noExtSPZ)
        let sniffedSPZ = try await AutodetectSceneReader(noExtSPZ).readAll()
        XCTAssertEqual(sniffedSPZ.count, points.count)

        let unknownFile = tmpDir.appendingPathComponent("mystery_unknown")
        try Data("RANDOM_BYTES_1234".utf8).write(to: unknownFile)
        do {
            _ = try await AutodetectSceneReader(unknownFile).readAll()
            XCTFail("Unknown format should fail")
        } catch let err as AutodetectSceneReader.Error {
            XCTAssertEqual(err, .cannotDetermineFormat)
        }
    }

    // MARK: - 4. Interleaved byteStride, Quantized Accessors, .gltf (data: & relative .bin), Node Transform & Single Point

    func testInterleavedQuantizedExternalGLTFNodeTransformAndSinglePoint() async throws {
        // 4A. Single-point boundary (uncompressed + SPZ-compressed) & empty-cloud rejection
        let single = makeSyntheticCloud(count: 1, shDegree: .sh0, seed: 1)
        let singleUncomp = try GLTFGaussianSplatWriter.encodeGLB(
            single,
            options: GLTFGaussianSplatWriteOptions(compression: .uncompressed)
        )
        XCTAssertEqual(try GLTFGaussianSplatReader.decode(singleUncomp).count, 1)

        let singleSPZ = try GLTFGaussianSplatWriter.encodeGLB(single)
        XCTAssertEqual(try GLTFGaussianSplatReader.decode(singleSPZ).count, 1)

        XCTAssertThrowsError(try GLTFGaussianSplatWriter.encodeGLB([])) { err in
            XCTAssertEqual(err as? GLTFGaussianSplatError, .emptyPointCloud)
        }

        // 4B. Interleaved buffer (byteStride = 64 > elementSize) + quantized snorm16 rotation + unorm16 opacity + unorm8 scale + linear colorSpace
        // 2 vertices × 64 bytes stride:
        // [0..12): POSITION (VEC3 float)
        // [12..20): ROTATION (VEC4 snorm16)
        // [20..24): SCALE (VEC3 unorm8 + 1 pad)
        // [24..28): OPACITY (SCALAR unorm16 + 2 pad)
        // [28..40): SH_DEGREE_0_COEF_0 (VEC3 float)
        // [40..64): extra padding
        let strideBytes = 64
        let vertCount = 2
        var interleavedBin = Data(count: vertCount * strideBytes)
        let refPositions: [SIMD3<Float>] = [SIMD3(1.0, 2.0, -3.0), SIMD3(-0.5, 0.25, 4.0)]
        let refQuats: [SIMD4<Float>] = [
            simd_normalize(SIMD4<Float>(0.1, -0.3, 0.5, 0.8)),
            simd_normalize(SIMD4<Float>(-0.4, 0.2, -0.2, 0.87))
        ]
        let refScalesU8: [SIMD3<UInt8>] = [SIMD3(64, 128, 255), SIMD3(32, 96, 192)]
        let refOpacU16: [UInt16] = [16384, 49152]
        // Linear RGB = (0.25, 0.5, 0.75) -> SH0 = (lin - 0.5) / SH_C0
        let refLinRGB = SIMD3<Float>(0.25, 0.5, 0.75)
        let refSH0 = (refLinRGB - 0.5) * SplatPoint.Color.INV_SH_C0

        interleavedBin.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!
            func putF32(_ v: Float, _ off: Int) {
                base.advanced(by: off).storeBytes(of: v.bitPattern.littleEndian, as: UInt32.self)
            }
            func putI16(_ v: Int16, _ off: Int) {
                base.advanced(by: off).storeBytes(of: v.littleEndian, as: Int16.self)
            }
            func putU16(_ v: UInt16, _ off: Int) {
                base.advanced(by: off).storeBytes(of: v.littleEndian, as: UInt16.self)
            }
            for i in 0..<vertCount {
                let row = i * strideBytes
                putF32(refPositions[i].x, row + 0)
                putF32(refPositions[i].y, row + 4)
                putF32(refPositions[i].z, row + 8)

                putI16(Int16(roundf(refQuats[i].x * 32767.0)), row + 12)
                putI16(Int16(roundf(refQuats[i].y * 32767.0)), row + 14)
                putI16(Int16(roundf(refQuats[i].z * 32767.0)), row + 16)
                putI16(Int16(roundf(refQuats[i].w * 32767.0)), row + 18)

                base.advanced(by: row + 20).storeBytes(of: refScalesU8[i].x, as: UInt8.self)
                base.advanced(by: row + 21).storeBytes(of: refScalesU8[i].y, as: UInt8.self)
                base.advanced(by: row + 22).storeBytes(of: refScalesU8[i].z, as: UInt8.self)

                putU16(refOpacU16[i], row + 24)

                putF32(refSH0.x, row + 28)
                putF32(refSH0.y, row + 32)
                putF32(refSH0.z, row + 36)
            }
        }

        let interleavedJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "extensionsUsed": ["KHR_gaussian_splatting"],
            "meshes": [[
                "primitives": [[
                    "mode": 0,
                    "attributes": [
                        "POSITION": 0,
                        "KHR_gaussian_splatting:ROTATION": 1,
                        "KHR_gaussian_splatting:SCALE": 2,
                        "KHR_gaussian_splatting:OPACITY": 3,
                        "KHR_gaussian_splatting:SH_DEGREE_0_COEF_0": 4
                    ],
                    "extensions": [
                        "KHR_gaussian_splatting": [
                            "kernel": "ellipse",
                            "colorSpace": "lin_rec709_display"
                        ]
                    ]
                ]]
            ]],
            "accessors": [
                ["bufferView": 0, "byteOffset": 0, "componentType": 5126, "count": vertCount, "type": "VEC3",
                 "min": [-0.5, 0.25, -3.0], "max": [1.0, 2.0, 4.0]],
                ["bufferView": 0, "byteOffset": 12, "componentType": 5122, "normalized": true, "count": vertCount, "type": "VEC4"],
                ["bufferView": 0, "byteOffset": 20, "componentType": 5121, "normalized": true, "count": vertCount, "type": "VEC3"],
                ["bufferView": 0, "byteOffset": 24, "componentType": 5123, "normalized": true, "count": vertCount, "type": "SCALAR"],
                ["bufferView": 0, "byteOffset": 28, "componentType": 5126, "count": vertCount, "type": "VEC3"]
            ],
            "bufferViews": [["buffer": 0, "byteOffset": 0, "byteLength": interleavedBin.count, "byteStride": strideBytes]],
            "buffers": [["byteLength": interleavedBin.count]]
        ]

        let interleavedGLB = GLBContainer.pack(
            jsonData: try JSONSerialization.data(withJSONObject: interleavedJSON),
            binData: interleavedBin
        )
        // Decode staying in LUF to inspect raw decoded attributes directly
        let decodedInterleaved = try GLTFGaussianSplatReader.decode(
            interleavedGLB,
            options: GLTFGaussianSplatReadOptions(targetCoordinateSystem: .luf, gltfCoordinateConvention: .luf)
        )
        XCTAssertEqual(decodedInterleaved.count, vertCount)
        for i in 0..<vertCount {
            XCTAssertLessThan(simd_distance(decodedInterleaved[i].position, refPositions[i]), 1e-5)
            XCTAssertLessThan(quaternionAngleDegrees(decodedInterleaved[i].rotation, simd_quatf(vector: refQuats[i])), 0.05)
            let expectedScale = SIMD3<Float>(
                Float(refScalesU8[i].x) / 255.0,
                Float(refScalesU8[i].y) / 255.0,
                Float(refScalesU8[i].z) / 255.0
            )
            XCTAssertLessThan(simd_reduce_max(simd_abs(decodedInterleaved[i].scale.asLinearFloat - expectedScale)), 1e-5)
            XCTAssertEqual(decodedInterleaved[i].opacity.asLinearFloat, Float(refOpacU16[i]) / 65535.0, accuracy: 1e-5)
            // lin_rec709_display 0.25 -> sRGB ≈ 0.5371
            XCTAssertEqual(decodedInterleaved[i].color.asSRGBFloat.x, 1.055 * powf(0.25, 1.0 / 2.4) - 0.055, accuracy: 1e-4)
        }

        // 4C. External .gltf with Base64 `data:` URI and same-directory relative `.bin` URI
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplatStereoGLTFExternal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var dataURIJSON = interleavedJSON
        dataURIJSON["buffers"] = [[
            "uri": "data:application/octet-stream;base64,\(interleavedBin.base64EncodedString())",
            "byteLength": interleavedBin.count
        ]]
        let dataURIGLTFData = try JSONSerialization.data(withJSONObject: dataURIJSON)
        let decodedDataURI = try GLTFGaussianSplatReader.decode(
            dataURIGLTFData,
            options: GLTFGaussianSplatReadOptions(targetCoordinateSystem: .luf, gltfCoordinateConvention: .luf)
        )
        XCTAssertEqual(decodedDataURI.count, vertCount)
        XCTAssertLessThan(simd_distance(decodedDataURI[0].position, refPositions[0]), 1e-5)

        let binURL = tmpDir.appendingPathComponent("splats.bin")
        try interleavedBin.write(to: binURL)
        var relURIJSON = interleavedJSON
        relURIJSON["buffers"] = [[
            "uri": "splats.bin",
            "byteLength": interleavedBin.count
        ]]
        let gltfURL = tmpDir.appendingPathComponent("scene.gltf")
        try JSONSerialization.data(withJSONObject: relURIJSON).write(to: gltfURL)
        let decodedRelFile = try await AutodetectSceneReader(gltfURL).readAll()
        XCTAssertEqual(decodedRelFile.count, vertCount)

        // 4D. Hierarchical static node transform (parent translation + 90° Y rotation, child positive scale [2, 3, 4])
        var nodeJSON = interleavedJSON
        let rotY90 = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(0, 1, 0))
        nodeJSON["scene"] = 0
        nodeJSON["scenes"] = [["nodes": [0]]]
        nodeJSON["nodes"] = [
            [
                "translation": [10.0, -5.0, 2.0],
                "rotation": [Double(rotY90.vector.x), Double(rotY90.vector.y), Double(rotY90.vector.z), Double(rotY90.vector.w)],
                "children": [1]
            ],
            [
                "scale": [2.0, 3.0, 4.0],
                "mesh": 0
            ]
        ]
        let nodeGLB = GLBContainer.pack(
            jsonData: try JSONSerialization.data(withJSONObject: nodeJSON),
            binData: interleavedBin
        )
        let transformed = try GLTFGaussianSplatReader.decode(
            nodeGLB,
            options: GLTFGaussianSplatReadOptions(targetCoordinateSystem: .luf, gltfCoordinateConvention: .luf)
        )
        XCTAssertEqual(transformed.count, vertCount)

        let p0Scaled = SIMD3<Float>(refPositions[0].x * 2.0, refPositions[0].y * 3.0, refPositions[0].z * 4.0)
        let p0Expected = rotY90.act(p0Scaled) + SIMD3<Float>(10.0, -5.0, 2.0)
        XCTAssertLessThan(simd_distance(transformed[0].position, p0Expected), 1e-4)

        let expectedRot0 = simd_normalize(rotY90 * simd_quatf(vector: refQuats[0]))
        XCTAssertLessThan(quaternionAngleDegrees(transformed[0].rotation, expectedRot0), 0.1)

        let expectedLinScale0 = SIMD3<Float>(
            Float(refScalesU8[0].x) / 255.0 * 2.0,
            Float(refScalesU8[0].y) / 255.0 * 3.0,
            Float(refScalesU8[0].z) / 255.0 * 4.0
        )
        XCTAssertLessThan(simd_reduce_max(simd_abs(transformed[0].scale.asLinearFloat - expectedLinScale0)), 1e-4)
    }

    // MARK: - 5. Corrupt, Spec-Violating & Malicious Input Rejection

    func testRejectsCorruptContainersSpecViolationsTraversalAndNonFiniteValues() throws {
        let validPoints = makeSyntheticCloud(count: 8, shDegree: .sh1, seed: 99)
        let validUncomp = try GLTFGaussianSplatWriter.encodeGLB(
            validPoints,
            options: GLTFGaussianSplatWriteOptions(compression: .uncompressed)
        )
        let validSPZ = try GLTFGaussianSplatWriter.encodeGLB(validPoints)

        // 5A. GLB container corruption
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(Data())) { err in
            XCTAssertEqual(err as? GLTFGaussianSplatError, .invalidGLBMagic)
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(Data("NOT_GLTF_HEADER!".utf8))) { err in
            XCTAssertEqual(err as? GLTFGaussianSplatError, .invalidGLBMagic)
        }

        // Unsupported GLB version (1 and 3)
        for badVer: UInt32 in [1, 3] {
            var mut = validUncomp
            var le = badVer.littleEndian
            withUnsafeBytes(of: &le) { mut.replaceSubrange(4..<8, with: $0) }
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(mut)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .unsupportedGLBVersion(badVer))
            }
        }

        // Declared length mismatch / truncated file
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(validUncomp.prefix(validUncomp.count - 4)))
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(validUncomp + Data([0, 0, 0, 0])))

        // Non-4-byte-aligned chunk length
        do {
            var mut = validUncomp
            let origJSONLen = GLBContainer.readUInt32LE(mut, at: 12)
            var badLen = (origJSONLen - 1).littleEndian
            withUnsafeBytes(of: &badLen) { mut.replaceSubrange(12..<16, with: $0) }
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(mut))
        }

        // First chunk not JSON
        do {
            var mut = validUncomp
            var badType = GLTFGaussianSplatConstants.chunkTypeBIN.littleEndian
            withUnsafeBytes(of: &badType) { mut.replaceSubrange(16..<20, with: $0) }
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(mut)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .missingJSONChunk)
            }
        }

        // Helper to mutate JSON inside a GLB
        func mutateGLB(_ base: Data, _ mutate: (inout [String: Any]) -> Void) throws -> Data {
            let parsed = try GLBContainer.parse(base)
            var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: parsed.jsonData) as? [String: Any])
            mutate(&obj)
            let newJSON = try JSONSerialization.data(withJSONObject: obj)
            return GLBContainer.pack(jsonData: newJSON, binData: parsed.binData)
        }

        // 5B. glTF version != 2.x
        let badGLTFVer = try mutateGLB(validUncomp) { $0["asset"] = ["version": "1.0"] }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(badGLTFVer)) { err in
            XCTAssertEqual(err as? GLTFGaussianSplatError, .unsupportedGLTFVersion("1.0"))
        }

        // 5C. Primitive mode != 0 (TRIANGLES = 4, and omitted -> defaults to 4)
        for badMode: Int? in [4, nil] {
            let mut = try mutateGLB(validUncomp) { obj in
                var meshes = obj["meshes"] as! [[String: Any]]
                var prims = meshes[0]["primitives"] as! [[String: Any]]
                if let badMode {
                    prims[0]["mode"] = badMode
                } else {
                    prims[0].removeValue(forKey: "mode")
                }
                meshes[0]["primitives"] = prims
                obj["meshes"] = meshes
            }
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(mut)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .unsupportedPrimitiveMode(4))
            }
        }

        // 5D. Sparse accessor rejection (both uncompressed and SPZ-compressed)
        for base in [validUncomp, validSPZ] {
            let sparseGLB = try mutateGLB(base) { obj in
                var accs = obj["accessors"] as! [[String: Any]]
                accs[0]["sparse"] = ["count": 1]
                obj["accessors"] = accs
            }
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(sparseGLB)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .unsupportedSparseAccessor(0))
            }
        }

        // 5E. Accessor count mismatch (both uncompressed and SPZ-compressed)
        for base in [validUncomp, validSPZ] {
            let mismatchGLB = try mutateGLB(base) { obj in
                var accs = obj["accessors"] as! [[String: Any]]
                accs[1]["count"] = 999
                obj["accessors"] = accs
            }
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(mismatchGLB)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .accessorCountMismatch(expected: 8, actual: 999))
            }
        }

        // 5F. bufferView out-of-bounds & integer overflow guard
        let oobBV = try mutateGLB(validUncomp) { obj in
            var bvs = obj["bufferViews"] as! [[String: Any]]
            bvs[0]["byteLength"] = 999_999
            obj["bufferViews"] = bvs
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(oobBV))

        let overflowBV = try mutateGLB(validUncomp) { obj in
            var bvs = obj["bufferViews"] as! [[String: Any]]
            bvs[0]["byteOffset"] = Int.max - 4
            obj["bufferViews"] = bvs
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(overflowBV))

        // 5G. Missing required SH_DEGREE_0_COEF_0 & partial/skipped SH bands
        let missingSH0 = try mutateGLB(validUncomp) { obj in
            var meshes = obj["meshes"] as! [[String: Any]]
            var prims = meshes[0]["primitives"] as! [[String: Any]]
            var attrs = prims[0]["attributes"] as! [String: Int]
            attrs.removeValue(forKey: GLTFGaussianSplatConstants.attrSH0)
            prims[0]["attributes"] = attrs
            meshes[0]["primitives"] = prims
            obj["meshes"] = meshes
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(missingSH0)) { err in
            XCTAssertEqual(err as? GLTFGaussianSplatError, .missingRequiredAttribute(GLTFGaussianSplatConstants.attrSH0))
        }

        let partialSH1 = try mutateGLB(validUncomp) { obj in
            var meshes = obj["meshes"] as! [[String: Any]]
            var prims = meshes[0]["primitives"] as! [[String: Any]]
            var attrs = prims[0]["attributes"] as! [String: Int]
            attrs.removeValue(forKey: GLTFGaussianSplatConstants.shAttributeName(degree: 1, index: 2))
            prims[0]["attributes"] = attrs
            meshes[0]["primitives"] = prims
            obj["meshes"] = meshes
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(partialSH1))

        let skippedSH1WithSH2 = try mutateGLB(validUncomp) { obj in
            var meshes = obj["meshes"] as! [[String: Any]]
            var prims = meshes[0]["primitives"] as! [[String: Any]]
            var attrs = prims[0]["attributes"] as! [String: Int]
            let sh1Acc = attrs[GLTFGaussianSplatConstants.shAttributeName(degree: 1, index: 0)]!
            for k in 0..<3 { attrs.removeValue(forKey: GLTFGaussianSplatConstants.shAttributeName(degree: 1, index: k)) }
            for k in 0..<5 { attrs[GLTFGaussianSplatConstants.shAttributeName(degree: 2, index: k)] = sh1Acc }
            prims[0]["attributes"] = attrs
            meshes[0]["primitives"] = prims
            obj["meshes"] = meshes
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(skippedSH1WithSH2))

        // 5H. External URI security: path traversal, absolute path, remote URLs
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplatStereoGLTFSecurity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let unsafeURIs: [String] = [
            "../secret.bin",
            "%2e%2e/secret.bin",
            "sub/../../secret.bin",
            "/etc/passwd"
        ]
        for badURI in unsafeURIs {
            let gltfJSON: [String: Any] = [
                "asset": ["version": "2.0"],
                "meshes": [["primitives": [["mode": 0, "attributes": [:], "extensions": ["KHR_gaussian_splatting": ["kernel": "ellipse", "colorSpace": "srgb_rec709_display"]]]]]],
                "buffers": [["uri": badURI, "byteLength": 16]]
            ]
            let data = try JSONSerialization.data(withJSONObject: gltfJSON)
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(data, baseDirectoryURL: tmpDir)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .unsafeExternalURI(badURI))
            }
        }

        let remoteURIs: [String] = [
            "https://example.com/splat.bin",
            "http://127.0.0.1:8080/splat.bin",
            "file:///tmp/splat.bin"
        ]
        for remoteURI in remoteURIs {
            let gltfJSON: [String: Any] = [
                "asset": ["version": "2.0"],
                "meshes": [["primitives": [["mode": 0, "attributes": [:], "extensions": ["KHR_gaussian_splatting": ["kernel": "ellipse", "colorSpace": "srgb_rec709_display"]]]]]],
                "buffers": [["uri": remoteURI, "byteLength": 16]]
            ]
            let data = try JSONSerialization.data(withJSONObject: gltfJSON)
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(data, baseDirectoryURL: tmpDir)) { err in
                XCTAssertEqual(err as? GLTFGaussianSplatError, .unsupportedRemoteURI(remoteURI))
            }
        }

        // 5I. Invalid node transforms: negative scale, shear matrix, cyclic graph
        let negScaleGLB = try mutateGLB(validUncomp) { obj in
            obj["nodes"] = [["mesh": 0, "scale": [-1.0, 1.0, 1.0]]]
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(negScaleGLB))

        let shearGLB = try mutateGLB(validUncomp) { obj in
            // Column-major matrix with shear xy = 0.5
            obj["nodes"] = [["mesh": 0, "matrix": [1, 0, 0, 0,  0.5, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1]]]
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(shearGLB))

        let cyclicGLB = try mutateGLB(validUncomp) { obj in
            obj["scenes"] = [["nodes": [0]]]
            obj["nodes"] = [
                ["children": [1]],
                ["children": [0], "mesh": 0]
            ]
        }
        XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(cyclicGLB))

        // 5J. Non-finite (NaN / Inf) & out-of-range attributes on encode & decode
        var nanPoint = validPoints[0]
        nanPoint.position.x = .nan
        XCTAssertThrowsError(try GLTFGaussianSplatWriter.encodeGLB([nanPoint]))

        var infPoint = validPoints[0]
        infPoint.position.z = .infinity
        XCTAssertThrowsError(try GLTFGaussianSplatWriter.encodeGLB([infPoint]))

        var negScalePoint = validPoints[0]
        negScalePoint.scale = .linearFloat(SIMD3(-0.1, 0.1, 0.1))
        XCTAssertThrowsError(try GLTFGaussianSplatWriter.encodeGLB([negScalePoint]))

        var badOpacityPoint = validPoints[0]
        badOpacityPoint.opacity = .linearFloat(1.5)
        XCTAssertThrowsError(try GLTFGaussianSplatWriter.encodeGLB([badOpacityPoint]))

        // Corrupt a float inside BIN chunk of uncompressed GLB to NaN -> reader must reject
        do {
            let parsed = try GLBContainer.parse(validUncomp)
            var badBin = try XCTUnwrap(parsed.binData)
            var nanBits = Float.nan.bitPattern.littleEndian
            withUnsafeBytes(of: &nanBits) { badBin.replaceSubrange(0..<4, with: $0) }
            let nanGLB = GLBContainer.pack(jsonData: parsed.jsonData, binData: badBin)
            XCTAssertThrowsError(try GLTFGaussianSplatReader.decode(nanGLB))
        }
    }
}
