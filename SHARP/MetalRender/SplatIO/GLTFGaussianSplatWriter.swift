import Foundation
import simd

/// Writes `[SplatPoint]` scenes to binary glTF 2.0 (`.glb`) using ratified `KHR_gaussian_splatting`
/// and optional nested SPZ compression (`KHR_gaussian_splatting_compression_spz_2` / `KHR_gaussian_splatting_compression_spz`).
public enum GLTFGaussianSplatWriter {

    public static func encodeGLB(
        _ points: [SplatPoint],
        options: GLTFGaussianSplatWriteOptions = GLTFGaussianSplatWriteOptions()
    ) throws -> Data {
        guard !points.isEmpty else {
            throw GLTFGaussianSplatError.emptyPointCloud
        }
        guard points.count <= GLTFGaussianSplatConstants.maxAllowedPointCount else {
            throw GLTFGaussianSplatError.invalidPointCount(points.count)
        }

        // Validate all inputs are finite and within valid ranges before emitting bytes
        var maxDegree: SHDegree = .sh0
        for (i, pt) in points.enumerated() {
            guard pt.position.x.isFinite && pt.position.y.isFinite && pt.position.z.isFinite else {
                throw GLTFGaussianSplatError.nonFiniteValue("position[\(i)]")
            }
            let linScale = pt.scale.asLinearFloat
            guard linScale.x.isFinite && linScale.y.isFinite && linScale.z.isFinite else {
                throw GLTFGaussianSplatError.nonFiniteValue("scale[\(i)]")
            }
            guard linScale.x >= 0 && linScale.y >= 0 && linScale.z >= 0 else {
                throw GLTFGaussianSplatError.invalidAttributeValue("Negative linear scale at index \(i)")
            }
            let linOpacity = pt.opacity.asLinearFloat
            guard linOpacity.isFinite else {
                throw GLTFGaussianSplatError.nonFiniteValue("opacity[\(i)]")
            }
            guard linOpacity >= 0.0 && linOpacity <= 1.0 else {
                throw GLTFGaussianSplatError.invalidAttributeValue("Opacity out of [0, 1] at index \(i): \(linOpacity)")
            }
            let qv = pt.rotation.vector
            guard qv.x.isFinite && qv.y.isFinite && qv.z.isFinite && qv.w.isFinite else {
                throw GLTFGaussianSplatError.nonFiniteValue("rotation[\(i)]")
            }
            let allSH = pt.color.asSphericalHarmonicFloat
            for c in allSH {
                guard c.x.isFinite && c.y.isFinite && c.z.isFinite else {
                    throw GLTFGaussianSplatError.nonFiniteValue("sh[\(i)]")
                }
            }
            let deg = pt.color.shDegree
            if deg > maxDegree { maxDegree = deg }
        }

        switch options.compression {
        case .uncompressed:
            return try encodeUncompressedGLB(points, maxDegree: maxDegree, options: options)
        case let .spz(version, flavor):
            return try encodeSPZCompressedGLB(
                points,
                maxDegree: maxDegree,
                spzVersion: version,
                flavor: flavor,
                options: options
            )
        }
    }

    public static func writeGLB(
        _ points: [SplatPoint],
        to url: URL,
        options: GLTFGaussianSplatWriteOptions = GLTFGaussianSplatWriteOptions()
    ) throws {
        let data = try encodeGLB(points, options: options)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Uncompressed KHR_gaussian_splatting GLB

    private static func encodeUncompressedGLB(
        _ points: [SplatPoint],
        maxDegree: SHDegree,
        options: GLTFGaussianSplatWriteOptions
    ) throws -> Data {
        let count = points.count
        let shDegree = Int(maxDegree.rawValue)
        let extraSHCount = maxDegree.extraCoefficientCount // 0, 3, 8, or 15
        let targetCoord = options.gltfCoordinateConvention.splatCoordinateSystem
        let converter = SplatCoordinateConverter(from: options.sourceCoordinateSystem, to: targetCoord)

        // Separate contiguous tightly-packed float32 buffers per attribute (all multiples of 4 bytes)
        var posBytes = Data(count: count * 12)
        var rotBytes = Data(count: count * 16)
        var scaleBytes = Data(count: count * 12)
        var opacityBytes = Data(count: count * 4)
        var sh0Bytes = Data(count: count * 12)
        var higherSHBytes = (0..<extraSHCount).map { _ in Data(count: count * 12) }

        var minPos = SIMD3<Float>(repeating: .infinity)
        var maxPos = SIMD3<Float>(repeating: -.infinity)

        var shScratchR = [Float](repeating: 0, count: max(1, extraSHCount))
        var shScratchG = [Float](repeating: 0, count: max(1, extraSHCount))
        var shScratchB = [Float](repeating: 0, count: max(1, extraSHCount))

        posBytes.withUnsafeMutableBytes { posRaw in
            rotBytes.withUnsafeMutableBytes { rotRaw in
                scaleBytes.withUnsafeMutableBytes { scaleRaw in
                    opacityBytes.withUnsafeMutableBytes { opaRaw in
                        sh0Bytes.withUnsafeMutableBytes { sh0Raw in
                            let posPtr = posRaw.baseAddress!
                            let rotPtr = rotRaw.baseAddress!
                            let scalePtr = scaleRaw.baseAddress!
                            let opaPtr = opaRaw.baseAddress!
                            let sh0Ptr = sh0Raw.baseAddress!

                            for i in 0..<count {
                                let pt = points[i]

                                let p = converter.convertPosition(pt.position)
                                minPos = simd_min(minPos, p)
                                maxPos = simd_max(maxPos, p)
                                writeFloat32LE(p.x, to: posPtr, offset: i * 12)
                                writeFloat32LE(p.y, to: posPtr, offset: i * 12 + 4)
                                writeFloat32LE(p.z, to: posPtr, offset: i * 12 + 8)

                                let qNorm = safeNormalizeXYZW(pt.rotation.vector)
                                let q = converter.convertQuaternionXYZW(qNorm)
                                writeFloat32LE(q.x, to: rotPtr, offset: i * 16)
                                writeFloat32LE(q.y, to: rotPtr, offset: i * 16 + 4)
                                writeFloat32LE(q.z, to: rotPtr, offset: i * 16 + 8)
                                writeFloat32LE(q.w, to: rotPtr, offset: i * 16 + 12)

                                let s = pt.scale.asLinearFloat
                                writeFloat32LE(s.x, to: scalePtr, offset: i * 12)
                                writeFloat32LE(s.y, to: scalePtr, offset: i * 12 + 4)
                                writeFloat32LE(s.z, to: scalePtr, offset: i * 12 + 8)

                                writeFloat32LE(pt.opacity.asLinearFloat, to: opaPtr, offset: i * 4)

                                let sh0 = pt.color.sh0
                                writeFloat32LE(sh0.x, to: sh0Ptr, offset: i * 12)
                                writeFloat32LE(sh0.y, to: sh0Ptr, offset: i * 12 + 4)
                                writeFloat32LE(sh0.z, to: sh0Ptr, offset: i * 12 + 8)
                            }
                        }
                    }
                }
            }
        }

        if extraSHCount > 0 {
            for i in 0..<count {
                let allSH = points[i].color.asSphericalHarmonicFloat
                for k in 0..<extraSHCount {
                    if k + 1 < allSH.count {
                        let c = allSH[k + 1]
                        shScratchR[k] = c.x
                        shScratchG[k] = c.y
                        shScratchB[k] = c.z
                    } else {
                        shScratchR[k] = 0
                        shScratchG[k] = 0
                        shScratchB[k] = 0
                    }
                }
                shScratchR.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: shDegree) }
                shScratchG.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: shDegree) }
                shScratchB.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: shDegree) }
                for k in 0..<extraSHCount {
                    higherSHBytes[k].withUnsafeMutableBytes { raw in
                        let ptr = raw.baseAddress!
                        writeFloat32LE(shScratchR[k], to: ptr, offset: i * 12)
                        writeFloat32LE(shScratchG[k], to: ptr, offset: i * 12 + 4)
                        writeFloat32LE(shScratchB[k], to: ptr, offset: i * 12 + 8)
                    }
                }
            }
        }

        // Assemble single BIN buffer + bufferViews + accessors
        var binData = Data()
        var bufferViews: [[String: Any]] = []
        var accessors: [[String: Any]] = []
        var attributes: [String: Int] = [:]

        func appendBufferView(_ chunk: Data) -> Int {
            let pad = (4 - (binData.count % 4)) % 4
            if pad > 0 { binData.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
            let offset = binData.count
            binData.append(chunk)
            let idx = bufferViews.count
            bufferViews.append([
                "buffer": 0,
                "byteOffset": offset,
                "byteLength": chunk.count,
                "target": GLTFGaussianSplatConstants.bufferViewTargetArrayBuffer
            ])
            return idx
        }

        func appendAccessor(
            semantic: String,
            bufferView: Int,
            type: String,
            min: [Double]? = nil,
            max: [Double]? = nil
        ) {
            var acc: [String: Any] = [
                "bufferView": bufferView,
                "byteOffset": 0,
                "componentType": GLTFGaussianSplatConstants.componentTypeFloat,
                "count": count,
                "type": type
            ]
            if let min { acc["min"] = min }
            if let max { acc["max"] = max }
            let idx = accessors.count
            accessors.append(acc)
            attributes[semantic] = idx
        }

        appendAccessor(
            semantic: GLTFGaussianSplatConstants.attrPosition,
            bufferView: appendBufferView(posBytes),
            type: "VEC3",
            min: [Double(minPos.x), Double(minPos.y), Double(minPos.z)],
            max: [Double(maxPos.x), Double(maxPos.y), Double(maxPos.z)]
        )
        appendAccessor(
            semantic: GLTFGaussianSplatConstants.attrRotation,
            bufferView: appendBufferView(rotBytes),
            type: "VEC4"
        )
        appendAccessor(
            semantic: GLTFGaussianSplatConstants.attrScale,
            bufferView: appendBufferView(scaleBytes),
            type: "VEC3"
        )
        appendAccessor(
            semantic: GLTFGaussianSplatConstants.attrOpacity,
            bufferView: appendBufferView(opacityBytes),
            type: "SCALAR"
        )
        appendAccessor(
            semantic: GLTFGaussianSplatConstants.attrSH0,
            bufferView: appendBufferView(sh0Bytes),
            type: "VEC3"
        )

        var shCursor = 0
        for deg in 1...3 where deg <= shDegree {
            let bandCount = 2 * deg + 1
            for k in 0..<bandCount {
                let name = GLTFGaussianSplatConstants.shAttributeName(degree: deg, index: k)
                appendAccessor(
                    semantic: name,
                    bufferView: appendBufferView(higherSHBytes[shCursor]),
                    type: "VEC3"
                )
                shCursor += 1
            }
        }

        let gltfJSON: [String: Any] = [
            "asset": [
                "version": "2.0",
                "generator": options.generator
            ],
            "extensionsUsed": [GLTFGaussianSplatConstants.baseExtensionName],
            "scene": 0,
            "scenes": [["nodes": [0]]],
            "nodes": [["mesh": 0]],
            "meshes": [[
                "primitives": [[
                    "mode": 0,
                    "attributes": attributes,
                    "extensions": [
                        GLTFGaussianSplatConstants.baseExtensionName: [
                            "kernel": GLTFGaussianSplatConstants.kernelEllipse,
                            "colorSpace": GLTFGaussianSplatConstants.colorSpaceSRGBRec709,
                            "projection": GLTFGaussianSplatConstants.projectionPerspective,
                            "sortingMethod": GLTFGaussianSplatConstants.sortingCameraDistance
                        ]
                    ]
                ]]
            ]],
            "accessors": accessors,
            "bufferViews": bufferViews,
            "buffers": [["byteLength": binData.count]]
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: gltfJSON, options: [.sortedKeys])
        return GLBContainer.pack(jsonData: jsonData, binData: binData)
    }

    // MARK: - SPZ-Compressed KHR_gaussian_splatting GLB

    private static func encodeSPZCompressedGLB(
        _ points: [SplatPoint],
        maxDegree: SHDegree,
        spzVersion: UInt32,
        flavor: GLTFSPZExtensionFlavor,
        options: GLTFGaussianSplatWriteOptions
    ) throws -> Data {
        let count = points.count
        let shDegree = Int(maxDegree.rawValue)

        // Encode SPZ payload via existing SPZCodec (always stored internally in SPZ default RUB).
        // When external glTF readers unpack with UnpackOptions.to = LUF (PR #2531), RUB -> LUF yields
        // the exact same orientation as our uncompressed LUF glTF writer.
        let spzOptions = SPZEncodeOptions(
            version: spzVersion,
            sourceCoordinateSystem: options.sourceCoordinateSystem,
            fractionalBits: SPZConstants.defaultFractionalBits,
            antialiased: options.antialiased,
            sh1Bits: options.sh1Bits,
            shRestBits: options.shRestBits,
            compressionLevel: options.zstdCompressionLevel
        )
        let spzData = try SPZCodec.encode(points, options: spzOptions)

        // Compute exact POSITION min/max in glTF space matching decompressed SPZ fixed-point positions
        // (satisfies glTF 2.0 core requirement and PR #2531 min/max conformance note).
        let targetGLTFCoord = options.gltfCoordinateConvention.splatCoordinateSystem
        let srcToRUB = SplatCoordinateConverter(from: options.sourceCoordinateSystem, to: .rub)
        let rubToGLTF = SplatCoordinateConverter(from: .rub, to: targetGLTFCoord)
        let fixedScale = Float(1 << Int(spzOptions.fractionalBits))
        let invFixedScale: Float = 1.0 / fixedScale

        var minPos = SIMD3<Float>(repeating: .infinity)
        var maxPos = SIMD3<Float>(repeating: -.infinity)
        for pt in points {
            let pRUB = srcToRUB.convertPosition(pt.position) * fixedScale
            let qx = Float(SPZCodec.clampedInt24(roundf(pRUB.x))) * invFixedScale
            let qy = Float(SPZCodec.clampedInt24(roundf(pRUB.y))) * invFixedScale
            let qz = Float(SPZCodec.clampedInt24(roundf(pRUB.z))) * invFixedScale
            let pGLTF = rubToGLTF.convertPosition(SIMD3<Float>(qx, qy, qz))
            minPos = simd_min(minPos, pGLTF)
            maxPos = simd_max(maxPos, pGLTF)
        }

        // Placeholder accessors without `bufferView` (data supplied by SPZ compression extension)
        var accessors: [[String: Any]] = []
        var attributes: [String: Int] = [:]

        func appendPlaceholderAccessor(
            semantic: String,
            type: String,
            min: [Double]? = nil,
            max: [Double]? = nil
        ) {
            var acc: [String: Any] = [
                "componentType": GLTFGaussianSplatConstants.componentTypeFloat,
                "count": count,
                "type": type
            ]
            if let min { acc["min"] = min }
            if let max { acc["max"] = max }
            let idx = accessors.count
            accessors.append(acc)
            attributes[semantic] = idx
        }

        appendPlaceholderAccessor(
            semantic: GLTFGaussianSplatConstants.attrPosition,
            type: "VEC3",
            min: [Double(minPos.x), Double(minPos.y), Double(minPos.z)],
            max: [Double(maxPos.x), Double(maxPos.y), Double(maxPos.z)]
        )
        appendPlaceholderAccessor(semantic: GLTFGaussianSplatConstants.attrRotation, type: "VEC4")
        appendPlaceholderAccessor(semantic: GLTFGaussianSplatConstants.attrScale, type: "VEC3")
        appendPlaceholderAccessor(semantic: GLTFGaussianSplatConstants.attrOpacity, type: "SCALAR")
        appendPlaceholderAccessor(semantic: GLTFGaussianSplatConstants.attrSH0, type: "VEC3")

        for deg in 1...3 where deg <= shDegree {
            let bandCount = 2 * deg + 1
            for k in 0..<bandCount {
                let name = GLTFGaussianSplatConstants.shAttributeName(degree: deg, index: k)
                appendPlaceholderAccessor(semantic: name, type: "VEC3")
            }
        }

        let spzExtName = flavor.rawValue
        let gltfJSON: [String: Any] = [
            "asset": [
                "version": "2.0",
                "generator": options.generator
            ],
            "extensionsUsed": [
                GLTFGaussianSplatConstants.baseExtensionName,
                spzExtName
            ],
            "extensionsRequired": [
                GLTFGaussianSplatConstants.baseExtensionName,
                spzExtName
            ],
            "scene": 0,
            "scenes": [["nodes": [0]]],
            "nodes": [["mesh": 0]],
            "meshes": [[
                "primitives": [[
                    "mode": 0,
                    "attributes": attributes,
                    "extensions": [
                        GLTFGaussianSplatConstants.baseExtensionName: [
                            "kernel": GLTFGaussianSplatConstants.kernelEllipse,
                            "colorSpace": GLTFGaussianSplatConstants.colorSpaceSRGBRec709,
                            "projection": GLTFGaussianSplatConstants.projectionPerspective,
                            "sortingMethod": GLTFGaussianSplatConstants.sortingCameraDistance,
                            "extensions": [
                                spzExtName: [
                                    "bufferView": 0
                                ]
                            ]
                        ]
                    ]
                ]]
            ]],
            "accessors": accessors,
            "bufferViews": [[
                "buffer": 0,
                "byteOffset": 0,
                "byteLength": spzData.count
            ]],
            "buffers": [[
                "byteLength": spzData.count
            ]]
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: gltfJSON, options: [.sortedKeys])
        return GLBContainer.pack(jsonData: jsonData, binData: spzData)
    }

    // MARK: - Helpers

    @inline(__always)
    private static func writeFloat32LE(_ value: Float, to base: UnsafeMutableRawPointer, offset: Int) {
        let bits = value.bitPattern.littleEndian
        base.advanced(by: offset).storeBytes(of: bits, as: UInt32.self)
    }

    @inline(__always)
    private static func safeNormalizeXYZW(_ q: SIMD4<Float>) -> SIMD4<Float> {
        let lenSq = simd_length_squared(q)
        if !lenSq.isFinite || lenSq < 1e-12 {
            return SIMD4<Float>(0, 0, 0, 1)
        }
        return q / sqrtf(lenSq)
    }
}
