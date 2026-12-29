import Foundation
import Metal
import simd

/// High-throughput direct `.spz` loader for Apple Silicon.
/// Decompresses SPZ v4 ZSTD streams in parallel (or legacy v1–v3 Gzip) and populates
/// `MetalBuffer<EncodedSplatPoint>` + optional `MetalBuffer<Float16>` directly across all CPU cores,
/// avoiding intermediate `[SplatPoint]` allocations.
public enum FastSPZLoader {

    public static func tryFastLoad(
        from url: URL,
        device: MTLDevice,
        options: SPZDecodeOptions = SPZDecodeOptions()
    ) throws -> FastSplatPLYReader.FastLoadResult? {
        guard url.isFileURL, url.pathExtension.lowercased() == "spz" else {
            return nil
        }
        let rawData = try Data(contentsOf: url, options: .mappedIfSafe)
        return try load(from: rawData, device: device, options: options)
    }

    public static func load(
        from data: Data,
        device: MTLDevice,
        options: SPZDecodeOptions = SPZDecodeOptions()
    ) throws -> FastSplatPLYReader.FastLoadResult {
        let packed = try SPZCodec.decodePacked(from: data)
        let header = packed.header
        let vertexCount = header.numPoints
        guard vertexCount > 0 else {
            throw SPZError.invalidPointCount(0)
        }

        let storedSHDegree = header.shDegree
        let storedSHDim = SPZConstants.dimForDegree(storedSHDegree)
        let clampedSHDegree = min(storedSHDegree, 3)
        let shDegreeEnum = SHDegree(rawValue: UInt8(clampedSHDegree)) ?? .sh0
        let clampedSHDim = SPZConstants.dimForDegree(clampedSHDegree)
        let coeffsPerSplat = clampedSHDim * 3

        let splatBuffer = try MetalBuffer<EncodedSplatPoint>(device: device, capacity: vertexCount)
        splatBuffer.count = vertexCount

        var shBuffer: MetalBuffer<Float16>? = nil
        if coeffsPerSplat > 0 {
            let totalCoeffs = vertexCount * coeffsPerSplat
            let buf = try MetalBuffer<Float16>(device: device, capacity: totalCoeffs)
            buf.count = totalCoeffs
            shBuffer = buf
        }

        let converter = SplatCoordinateConverter(
            from: header.storageCoordinateSystem,
            to: options.targetCoordinateSystem
        )
        let usesFloat16 = header.usesFloat16Positions
        let usesSmallestThree = header.usesQuaternionSmallestThree
        let posScale: Float = 1.0 / Float(1 << header.fractionalBits)

        let processorCount = ProcessInfo.processInfo.activeProcessorCount
        let taskCount = min(max(processorCount * 2, 4), 32)
        let chunkSize = (vertexCount + taskCount - 1) / taskCount

        var chunkMinPos = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: .infinity), count: taskCount)
        var chunkMaxPos = [SIMD3<Float>](repeating: SIMD3<Float>(repeating: -.infinity), count: taskCount)

        var bbox = MetalBoundingBox()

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
                                let shInPtr = storedSHDim > 0 ? shRaw.bindMemory(to: UInt8.self).baseAddress! : nil

                                let splatDest = splatBuffer.values
                                let shDest = shBuffer?.values

                                chunkMinPos.withUnsafeMutableBufferPointer { minPtr in
                                    chunkMaxPos.withUnsafeMutableBufferPointer { maxPtr in
                                        DispatchQueue.concurrentPerform(iterations: taskCount) { taskIdx in
                                            let start = taskIdx * chunkSize
                                            let end = min(start + chunkSize, vertexCount)
                                            guard start < end else { return }

                                            var localMin = SIMD3<Float>(repeating: .infinity)
                                            var localMax = SIMD3<Float>(repeating: -.infinity)

                                            var shR = [Float](repeating: 0, count: max(1, storedSHDim))
                                            var shG = [Float](repeating: 0, count: max(1, storedSHDim))
                                            var shB = [Float](repeating: 0, count: max(1, storedSHDim))

                                            for i in start..<end {
                                                let rawPos: SIMD3<Float>
                                                if usesFloat16 {
                                                    let base = i * 6
                                                    rawPos = SIMD3<Float>(
                                                        Float(Float16(bitPattern: SPZCodec.readUInt16LE(posPtr, at: base))),
                                                        Float(Float16(bitPattern: SPZCodec.readUInt16LE(posPtr, at: base + 2))),
                                                        Float(Float16(bitPattern: SPZCodec.readUInt16LE(posPtr, at: base + 4)))
                                                    )
                                                } else {
                                                    let base = i * 9
                                                    rawPos = SIMD3<Float>(
                                                        Float(SPZCodec.readInt24LE(posPtr, at: base)) * posScale,
                                                        Float(SPZCodec.readInt24LE(posPtr, at: base + 3)) * posScale,
                                                        Float(SPZCodec.readInt24LE(posPtr, at: base + 6)) * posScale
                                                    )
                                                }
                                                let pos = converter.convertPosition(rawPos)
                                                localMin = simd_min(localMin, pos)
                                                localMax = simd_max(localMax, pos)

                                                let opacity = Float(alphaPtr[i]) / 255.0

                                                let cBase = i * 3
                                                let sh0 = SIMD3<Float>(
                                                    ((Float(colorPtr[cBase + 0]) / 255.0) - 0.5) / SPZConstants.colorScale,
                                                    ((Float(colorPtr[cBase + 1]) / 255.0) - 0.5) / SPZConstants.colorScale,
                                                    ((Float(colorPtr[cBase + 2]) / 255.0) - 0.5) / SPZConstants.colorScale
                                                )

                                                let sBase = i * 3
                                                let scale = SIMD3<Float>(
                                                    expf(Float(scalePtr[sBase + 0]) / 16.0 - 10.0),
                                                    expf(Float(scalePtr[sBase + 1]) / 16.0 - 10.0),
                                                    expf(Float(scalePtr[sBase + 2]) / 16.0 - 10.0)
                                                )

                                                let qRaw: SIMD4<Float>
                                                if usesSmallestThree {
                                                    qRaw = SPZCodec.unpackQuaternionSmallestThree(from: rotPtr.advanced(by: i * 4))
                                                } else {
                                                    qRaw = SPZCodec.unpackQuaternionFirstThree(from: rotPtr.advanced(by: i * 3))
                                                }
                                                let q = simd_normalize(simd_quatf(vector: converter.convertQuaternionXYZW(qRaw)))

                                                let transform = simd_float3x3(q) * simd_float3x3(diagonal: scale)
                                                let cov3D = transform * transform.transpose

                                                let minScale = min(scale.x, min(scale.y, scale.z))
                                                let localNormal: SIMD3<Float>
                                                if scale.z == minScale {
                                                    localNormal = SIMD3<Float>(0, 0, 1)
                                                } else if scale.y == minScale {
                                                    localNormal = SIMD3<Float>(0, 1, 0)
                                                } else {
                                                    localNormal = SIMD3<Float>(1, 0, 0)
                                                }
                                                let worldNormal = simd_normalize(q.act(localNormal))

                                                splatDest[i] = EncodedSplatPoint(
                                                    position: MTLPackedFloat3Make(pos.x, pos.y, pos.z),
                                                    colorSH0: PackedRGBHalf4(
                                                        r: Float16(sh0.x),
                                                        g: Float16(sh0.y),
                                                        b: Float16(sh0.z),
                                                        a: Float16(opacity)
                                                    ),
                                                    covA: PackedHalf3(
                                                        x: Float16(cov3D[0, 0]),
                                                        y: Float16(cov3D[0, 1]),
                                                        z: Float16(cov3D[0, 2])
                                                    ),
                                                    covB: PackedHalf3(
                                                        x: Float16(cov3D[1, 1]),
                                                        y: Float16(cov3D[1, 2]),
                                                        z: Float16(cov3D[2, 2])
                                                    ),
                                                    normal: PackedHalf3(
                                                        x: Float16(worldNormal.x),
                                                        y: Float16(worldNormal.y),
                                                        z: Float16(worldNormal.z)
                                                    )
                                                )

                                                if let shOut = shDest, let shIn = shInPtr {
                                                    let inBase = i * storedSHDim * 3
                                                    for k in 0..<storedSHDim {
                                                        shR[k] = SPZCodec.unquantizeSH(shIn[inBase + k * 3 + 0])
                                                        shG[k] = SPZCodec.unquantizeSH(shIn[inBase + k * 3 + 1])
                                                        shB[k] = SPZCodec.unquantizeSH(shIn[inBase + k * 3 + 2])
                                                    }
                                                    shR.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: storedSHDegree) }
                                                    shG.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: storedSHDegree) }
                                                    shB.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: storedSHDegree) }

                                                    let outBase = i * coeffsPerSplat
                                                    for k in 0..<clampedSHDim {
                                                        shOut[outBase + k * 3 + 0] = Float16(shR[k])
                                                        shOut[outBase + k * 3 + 1] = Float16(shG[k])
                                                        shOut[outBase + k * 3 + 2] = Float16(shB[k])
                                                    }
                                                }
                                            }

                                            minPtr[taskIdx] = localMin
                                            maxPtr[taskIdx] = localMax
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var globalMin = SIMD3<Float>(repeating: .infinity)
        var globalMax = SIMD3<Float>(repeating: -.infinity)
        for idx in 0..<taskCount {
            globalMin = simd_min(globalMin, chunkMinPos[idx])
            globalMax = simd_max(globalMax, chunkMaxPos[idx])
        }
        bbox.minPoint = globalMin
        bbox.maxPoint = globalMax

        let chunk = SplatChunk(splats: splatBuffer, shCoefficients: shBuffer, shDegree: shDegreeEnum)
        return FastSplatPLYReader.FastLoadResult(chunk: chunk, boundingBox: bbox)
    }
}
