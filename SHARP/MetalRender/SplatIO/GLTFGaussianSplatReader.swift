import Foundation
import Metal
import simd

/// Reads glTF 2.0 (`.glb` and `.gltf`) 3D Gaussian Splatting scenes implementing
/// `KHR_gaussian_splatting` (uncompressed) and SPZ compression sub-extensions
/// (`KHR_gaussian_splatting_compression_spz_2` / `KHR_gaussian_splatting_compression_spz`).
public final class GLTFGaussianSplatReader: SplatSceneReader {
    private enum Source {
        case url(URL)
        case data(Data, baseDirectoryURL: URL?)
    }

    private let source: Source
    private let options: GLTFGaussianSplatReadOptions

    public init(_ url: URL, options: GLTFGaussianSplatReadOptions = GLTFGaussianSplatReadOptions()) throws {
        self.source = .url(url)
        self.options = options
    }

    public init(
        _ data: Data,
        baseDirectoryURL: URL? = nil,
        options: GLTFGaussianSplatReadOptions = GLTFGaussianSplatReadOptions()
    ) {
        self.source = .data(data, baseDirectoryURL: baseDirectoryURL)
        self.options = options
    }

    public func read() async throws -> AsyncThrowingStream<[SplatPoint], Swift.Error> {
        let source = self.source
        let options = self.options

        return AsyncThrowingStream { continuation in
            Task.detached(priority: .userInitiated) {
                do {
                    let points: [SplatPoint]
                    switch source {
                    case let .url(url):
                        points = try Self.decode(contentsOf: url, options: options)
                    case let .data(data, baseDir):
                        points = try Self.decode(data, baseDirectoryURL: baseDir, options: options)
                    }
                    let batchSize = 65_536
                    var offset = 0
                    while offset < points.count {
                        if Task.isCancelled { break }
                        let end = min(offset + batchSize, points.count)
                        continuation.yield(Array(points[offset..<end]))
                        offset = end
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    // MARK: - Synchronous Decode / Metadata / Fast Metal Load

    public static func decode(
        contentsOf url: URL,
        options: GLTFGaussianSplatReadOptions = GLTFGaussianSplatReadOptions()
    ) throws -> [SplatPoint] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try decode(data, baseDirectoryURL: url.deletingLastPathComponent(), options: options)
    }

    public static func decode(
        _ data: Data,
        baseDirectoryURL: URL? = nil,
        options: GLTFGaussianSplatReadOptions = GLTFGaussianSplatReadOptions()
    ) throws -> [SplatPoint] {
        let parsed = try parseDocument(data, baseDirectoryURL: baseDirectoryURL)
        return try decodeAllPrimitives(parsed, options: options).points
    }

    public static func inspectMetadata(
        _ data: Data,
        baseDirectoryURL: URL? = nil
    ) throws -> GLTFGaussianSplatMetadata {
        let parsed = try parseDocument(data, baseDirectoryURL: baseDirectoryURL)
        guard let first = parsed.primitiveInstances.first else {
            throw GLTFGaussianSplatError.missingGaussianSplatPrimitive
        }
        let ext = first.extensionObject
        let spzInfo = resolveSPZCompression(primitive: first.primitive, baseExt: ext)

        var totalPoints = 0
        var maxDegree = 0
        for inst in parsed.primitiveInstances {
            if let spz = resolveSPZCompression(primitive: inst.primitive, baseExt: inst.extensionObject) {
                let spzData = try extractBufferViewData(
                    bufferViewIndex: spz.bufferView,
                    document: parsed.document,
                    buffers: parsed.buffers
                )
                let hdr = try SPZCodec.inspectHeader(from: spzData)
                totalPoints += hdr.numPoints
                maxDegree = max(maxDegree, min(hdr.shDegree, 3))
            } else {
                let posIdx = try requireAttribute(GLTFGaussianSplatConstants.attrPosition, in: inst.primitive)
                let posAcc = try getAccessor(posIdx, in: parsed.document)
                totalPoints += posAcc.count
                let shInfo = try validateSHAttributes(in: inst.primitive)
                maxDegree = max(maxDegree, shInfo.degree)
            }
        }

        return GLTFGaussianSplatMetadata(
            assetVersion: parsed.document.asset.version,
            generator: parsed.document.asset.generator,
            kernel: ext.kernel ?? GLTFGaussianSplatConstants.kernelEllipse,
            colorSpace: ext.colorSpace ?? GLTFGaussianSplatConstants.colorSpaceSRGBRec709,
            projection: ext.projection ?? GLTFGaussianSplatConstants.projectionPerspective,
            sortingMethod: ext.sortingMethod ?? GLTFGaussianSplatConstants.sortingCameraDistance,
            spzCompressionExtension: spzInfo?.extensionName,
            pointCount: totalPoints,
            shDegree: maxDegree
        )
    }

    /// Fast direct Metal loader for single-primitive SPZ-compressed `.glb`/`.gltf` with identity node transform.
    /// Returns `nil` when the file is not `.glb`/`.gltf` or cannot use the direct SPZ fast path (caller falls back to generic reader).
    public static func tryFastLoad(
        from url: URL,
        device: MTLDevice,
        options: GLTFGaussianSplatReadOptions = GLTFGaussianSplatReadOptions()
    ) throws -> FastSplatPLYReader.FastLoadResult? {
        guard url.isFileURL else { return nil }
        let ext = url.pathExtension.lowercased()
        guard ext == "glb" || ext == "gltf" else { return nil }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let parsed = try parseDocument(data, baseDirectoryURL: url.deletingLastPathComponent())
        guard parsed.primitiveInstances.count == 1,
              let only = parsed.primitiveInstances.first,
              only.worldTransform.isIdentity,
              (only.primitive.mode ?? 4) == 0,
              (only.extensionObject.kernel == nil || only.extensionObject.kernel == GLTFGaussianSplatConstants.kernelEllipse),
              let spz = resolveSPZCompression(primitive: only.primitive, baseExt: only.extensionObject) else {
            return nil
        }

        let spzData = try extractBufferViewData(
            bufferViewIndex: spz.bufferView,
            document: parsed.document,
            buffers: parsed.buffers
        )
        let header = try SPZCodec.inspectHeader(from: spzData)
        for (_, accIdx) in only.primitive.attributes {
            let acc = try getAccessor(accIdx, in: parsed.document)
            if acc.sparse != nil || acc.count != header.numPoints {
                return nil
            }
        }
        // SPZ internally uses RUB (or its embedded Adobe coordinate extension).
        // When node transform is identity, SPZ(RUB) -> glTF(LUF) -> target(RDF) simplifies directly
        // to targetCoordinateSystem when gltfCoordinateConvention == .luf and target == .rdf, or via SPZDecodeOptions.
        if options.gltfCoordinateConvention == .luf {
            return try FastSPZLoader.load(
                from: spzData,
                device: device,
                options: SPZDecodeOptions(targetCoordinateSystem: options.targetCoordinateSystem)
            )
        }
        return nil
    }

    // MARK: - Internal Document Parsing & Node Traversal

    private struct DecomposedTransform {
        let isIdentity: Bool
        let matrix: simd_float4x4
        let translation: SIMD3<Float>
        let rotation: simd_quatf
        let scale: SIMD3<Float>
        let rotationMatrix3x3: simd_float3x3

        static let identity = DecomposedTransform(
            isIdentity: true,
            matrix: matrix_identity_float4x4,
            translation: .zero,
            rotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
            scale: SIMD3<Float>(1, 1, 1),
            rotationMatrix3x3: matrix_identity_float3x3
        )
    }

    private struct PrimitiveInstance {
        let primitive: GLTFPrimitiveJSON
        let extensionObject: GLTFKHRGaussianSplattingJSON
        let worldTransform: DecomposedTransform
    }

    private struct ParsedDocument {
        let document: GLTFDocumentJSON
        let buffers: [Data]
        let primitiveInstances: [PrimitiveInstance]
    }

    private static func parseDocument(_ data: Data, baseDirectoryURL: URL?) throws -> ParsedDocument {
        let jsonData: Data
        let embeddedBin: Data?

        if GLBContainer.isGLB(data) {
            let parsed = try GLBContainer.parse(data)
            jsonData = parsed.jsonData
            embeddedBin = parsed.binData
        } else {
            // Reject obviously binary non-JSON inputs quickly (e.g., corrupted magic bytes)
            guard let firstNonWS = data.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }),
                  firstNonWS == UInt8(ascii: "{") else {
                throw GLTFGaussianSplatError.invalidGLBMagic
            }
            jsonData = data
            embeddedBin = nil
        }

        let document: GLTFDocumentJSON
        do {
            document = try JSONDecoder().decode(GLTFDocumentJSON.self, from: jsonData)
        } catch {
            throw GLTFGaussianSplatError.invalidJSON(error.localizedDescription)
        }

        // glTF 2.0 version validation
        let versionParts = document.asset.version.split(separator: ".")
        guard let majorStr = versionParts.first, majorStr == "2" else {
            throw GLTFGaussianSplatError.unsupportedGLTFVersion(document.asset.version)
        }

        // Resolve all buffers
        var resolvedBuffers: [Data] = []
        if let bufferDefs = document.buffers {
            resolvedBuffers.reserveCapacity(bufferDefs.count)
            for (idx, bufDef) in bufferDefs.enumerated() {
                guard bufDef.byteLength >= 0 else {
                    throw GLTFGaussianSplatError.invalidBufferReference("Buffer \(idx) has negative byteLength")
                }
                let bufData: Data
                if let uri = bufDef.uri {
                    bufData = try GLBContainer.resolveBufferURI(uri, baseDirectoryURL: baseDirectoryURL)
                } else if idx == 0, let bin = embeddedBin {
                    bufData = bin
                } else {
                    throw GLTFGaussianSplatError.invalidBufferReference("Buffer \(idx) has no URI and no GLB BIN chunk")
                }
                guard bufData.count >= bufDef.byteLength else {
                    throw GLTFGaussianSplatError.outOfBoundsAccess("Buffer \(idx) actual bytes (\(bufData.count)) < declared byteLength (\(bufDef.byteLength))")
                }
                resolvedBuffers.append(bufData)
            }
        }

        // Traverse scene graph to collect KHR_gaussian_splatting primitives and their world transforms
        let meshes = document.meshes ?? []
        var instances: [PrimitiveInstance] = []

        if let nodes = document.nodes, !nodes.isEmpty {
            let rootIndices: [Int]
            if let scenes = document.scenes, !scenes.isEmpty {
                let sceneIdx = document.scene ?? 0
                guard sceneIdx >= 0 && sceneIdx < scenes.count else {
                    throw GLTFGaussianSplatError.invalidJSON("Scene index \(sceneIdx) out of bounds")
                }
                rootIndices = scenes[sceneIdx].nodes ?? []
            } else {
                // Find root nodes (not referenced as children)
                var childSet = Set<Int>()
                for n in nodes {
                    for c in n.children ?? [] { childSet.insert(c) }
                }
                rootIndices = nodes.indices.filter { !childSet.contains($0) }
            }

            var visiting = Set<Int>()
            func visit(nodeIndex: Int, parentMatrix: simd_double4x4) throws {
                guard nodeIndex >= 0 && nodeIndex < nodes.count else {
                    throw GLTFGaussianSplatError.invalidJSON("Node index \(nodeIndex) out of bounds")
                }
                guard !visiting.contains(nodeIndex) else {
                    throw GLTFGaussianSplatError.invalidNodeTransform("Cycle detected at node \(nodeIndex)")
                }
                visiting.insert(nodeIndex)
                defer { visiting.remove(nodeIndex) }

                let node = nodes[nodeIndex]
                let localMatrix = try buildLocalMatrix(for: node)
                let worldMatrix = parentMatrix * localMatrix

                if let meshIdx = node.mesh {
                    guard meshIdx >= 0 && meshIdx < meshes.count else {
                        throw GLTFGaussianSplatError.invalidJSON("Mesh index \(meshIdx) out of bounds")
                    }
                    let mesh = meshes[meshIdx]
                    let decomposed = try decomposeAndValidateNodeTransform(worldMatrix)
                    for prim in mesh.primitives {
                        if let ext = extractBaseGaussianExtension(from: prim) {
                            instances.append(PrimitiveInstance(
                                primitive: prim,
                                extensionObject: ext,
                                worldTransform: decomposed
                            ))
                        }
                    }
                }
                for childIdx in node.children ?? [] {
                    try visit(nodeIndex: childIdx, parentMatrix: worldMatrix)
                }
            }

            for rootIdx in rootIndices {
                try visit(nodeIndex: rootIdx, parentMatrix: matrix_identity_double4x4)
            }
        } else {
            // Fallback: glTF without nodes/scenes (mesh-only documents)
            for mesh in meshes {
                for prim in mesh.primitives {
                    if let ext = extractBaseGaussianExtension(from: prim) {
                        instances.append(PrimitiveInstance(
                            primitive: prim,
                            extensionObject: ext,
                            worldTransform: .identity
                        ))
                    }
                }
            }
        }

        guard !instances.isEmpty else {
            throw GLTFGaussianSplatError.missingGaussianSplatPrimitive
        }

        return ParsedDocument(document: document, buffers: resolvedBuffers, primitiveInstances: instances)
    }

    private static func extractBaseGaussianExtension(from primitive: GLTFPrimitiveJSON) -> GLTFKHRGaussianSplattingJSON? {
        if let base = primitive.extensions?.gaussianSplatting {
            return base
        }
        // Tolerate legacy draft files with direct primitive.extensions SPZ compression
        if primitive.extensions?.directSPZ2 != nil || primitive.extensions?.directSPZ != nil {
            return GLTFKHRGaussianSplattingJSON(
                kernel: GLTFGaussianSplatConstants.kernelEllipse,
                colorSpace: GLTFGaussianSplatConstants.colorSpaceSRGBRec709,
                projection: GLTFGaussianSplatConstants.projectionPerspective,
                sortingMethod: GLTFGaussianSplatConstants.sortingCameraDistance,
                extensions: nil
            )
        }
        return nil
    }

    private static func resolveSPZCompression(
        primitive: GLTFPrimitiveJSON,
        baseExt: GLTFKHRGaussianSplattingJSON
    ) -> (bufferView: Int, extensionName: String)? {
        if let spz2 = baseExt.extensions?.spz2 {
            return (spz2.bufferView, GLTFGaussianSplatConstants.spz2ExtensionName)
        }
        if let spz = baseExt.extensions?.spz {
            return (spz.bufferView, GLTFGaussianSplatConstants.spzExtensionName)
        }
        if let direct2 = primitive.extensions?.directSPZ2 {
            return (direct2.bufferView, GLTFGaussianSplatConstants.spz2ExtensionName)
        }
        if let direct = primitive.extensions?.directSPZ {
            return (direct.bufferView, GLTFGaussianSplatConstants.spzExtensionName)
        }
        return nil
    }

    // MARK: - Decoding Primitives

    private static func decodeAllPrimitives(
        _ parsed: ParsedDocument,
        options: GLTFGaussianSplatReadOptions
    ) throws -> (points: [SplatPoint], shDegree: Int) {
        var allPoints: [SplatPoint] = []
        var maxDegree = 0

        for inst in parsed.primitiveInstances {
            // Mode MUST be 0 (POINTS) per KHR_gaussian_splatting specification
            let mode = inst.primitive.mode ?? 4 // glTF 2.0 default mode is 4 (TRIANGLES)
            guard mode == 0 else {
                throw GLTFGaussianSplatError.unsupportedPrimitiveMode(mode)
            }

            if let kernel = inst.extensionObject.kernel,
               kernel != GLTFGaussianSplatConstants.kernelEllipse {
                throw GLTFGaussianSplatError.unsupportedExtension("Unsupported kernel '\(kernel)'")
            }

            let pts: [SplatPoint]
            if let spz = resolveSPZCompression(primitive: inst.primitive, baseExt: inst.extensionObject) {
                pts = try decodeSPZCompressedPrimitive(
                    inst: inst,
                    spzBufferView: spz.bufferView,
                    document: parsed.document,
                    buffers: parsed.buffers,
                    options: options
                )
            } else {
                pts = try decodeUncompressedPrimitive(
                    inst: inst,
                    document: parsed.document,
                    buffers: parsed.buffers,
                    options: options
                )
            }

            if let firstDeg = pts.first?.color.shDegree.rawValue {
                maxDegree = max(maxDegree, Int(firstDeg))
            }
            allPoints.append(contentsOf: pts)
            if allPoints.count > GLTFGaussianSplatConstants.maxAllowedPointCount {
                throw GLTFGaussianSplatError.invalidPointCount(allPoints.count)
            }
        }

        return (allPoints, maxDegree)
    }

    private static func decodeSPZCompressedPrimitive(
        inst: PrimitiveInstance,
        spzBufferView: Int,
        document: GLTFDocumentJSON,
        buffers: [Data],
        options: GLTFGaussianSplatReadOptions
    ) throws -> [SplatPoint] {
        // Validate any declared placeholder accessors are non-sparse and count-consistent if present
        let spzData = try extractBufferViewData(
            bufferViewIndex: spzBufferView,
            document: document,
            buffers: buffers
        )
        let header = try SPZCodec.inspectHeader(from: spzData)
        guard header.numPoints > 0 && header.numPoints <= GLTFGaussianSplatConstants.maxAllowedPointCount else {
            throw GLTFGaussianSplatError.invalidPointCount(header.numPoints)
        }

        for (_, accIdx) in inst.primitive.attributes {
            let acc = try getAccessor(accIdx, in: document)
            if acc.sparse != nil {
                throw GLTFGaussianSplatError.unsupportedSparseAccessor(accIdx)
            }
            if acc.count != header.numPoints {
                throw GLTFGaussianSplatError.accessorCountMismatch(expected: header.numPoints, actual: acc.count)
            }
        }

        let gltfCoord = options.gltfCoordinateConvention.splatCoordinateSystem
        // Decode SPZ into glTF coordinate space first (per PR #2531 Conformance: UnpackOptions.to = LUF)
        var pointsInGLTF = try SPZCodec.decode(
            spzData,
            options: SPZDecodeOptions(targetCoordinateSystem: gltfCoord)
        )

        if !inst.worldTransform.isIdentity {
            applyNodeTransform(inst.worldTransform, to: &pointsInGLTF)
        }

        let converter = SplatCoordinateConverter(from: gltfCoord, to: options.targetCoordinateSystem)
        if !converter.isIdentity {
            convertPointsInPlace(&pointsInGLTF, using: converter)
        }
        return pointsInGLTF
    }

    private static func decodeUncompressedPrimitive(
        inst: PrimitiveInstance,
        document: GLTFDocumentJSON,
        buffers: [Data],
        options: GLTFGaussianSplatReadOptions
    ) throws -> [SplatPoint] {
        // Ratified KHR_gaussian_splatting requires kernel & colorSpace (allow default fallback only if absent in draft)
        let posIdx = try requireAttribute(GLTFGaussianSplatConstants.attrPosition, in: inst.primitive)
        let rotIdx = try requireAttribute(GLTFGaussianSplatConstants.attrRotation, in: inst.primitive)
        let scaleIdx = try requireAttribute(GLTFGaussianSplatConstants.attrScale, in: inst.primitive)
        let opacityIdx = try requireAttribute(GLTFGaussianSplatConstants.attrOpacity, in: inst.primitive)
        let sh0Idx = try requireAttribute(GLTFGaussianSplatConstants.attrSH0, in: inst.primitive)

        let shInfo = try validateSHAttributes(in: inst.primitive)

        let posAcc = try getAccessor(posIdx, in: document)
        let count = posAcc.count
        guard count > 0 && count <= GLTFGaussianSplatConstants.maxAllowedPointCount else {
            throw GLTFGaussianSplatError.invalidPointCount(count)
        }

        let positions = try readVec3Float(
            accessorIndex: posIdx,
            attributeName: GLTFGaussianSplatConstants.attrPosition,
            expectedCount: count,
            allowedComponentTypes: [GLTFGaussianSplatConstants.componentTypeFloat],
            document: document,
            buffers: buffers
        )

        let rotations = try readVec4Quaternion(
            accessorIndex: rotIdx,
            attributeName: GLTFGaussianSplatConstants.attrRotation,
            expectedCount: count,
            document: document,
            buffers: buffers
        )

        let scales = try readVec3Scale(
            accessorIndex: scaleIdx,
            attributeName: GLTFGaussianSplatConstants.attrScale,
            expectedCount: count,
            document: document,
            buffers: buffers
        )

        let opacities = try readScalarOpacity(
            accessorIndex: opacityIdx,
            attributeName: GLTFGaussianSplatConstants.attrOpacity,
            expectedCount: count,
            document: document,
            buffers: buffers
        )

        let sh0List = try readVec3Float(
            accessorIndex: sh0Idx,
            attributeName: GLTFGaussianSplatConstants.attrSH0,
            expectedCount: count,
            allowedComponentTypes: [GLTFGaussianSplatConstants.componentTypeFloat],
            document: document,
            buffers: buffers
        )

        var higherSH: [[SIMD3<Float>]] = []
        higherSH.reserveCapacity(shInfo.higherOrderAccessorIndices.count)
        for (name, accIdx) in shInfo.higherOrderAccessorIndices {
            let values = try readVec3Float(
                accessorIndex: accIdx,
                attributeName: name,
                expectedCount: count,
                allowedComponentTypes: [GLTFGaussianSplatConstants.componentTypeFloat],
                document: document,
                buffers: buffers
            )
            higherSH.append(values)
        }

        let isLinearColorSpace = (inst.extensionObject.colorSpace == GLTFGaussianSplatConstants.colorSpaceLinearRec709)

        var points: [SplatPoint] = []
        points.reserveCapacity(count)

        let higherCount = higherSH.count
        for i in 0..<count {
            let pos = positions[i]
            let linearScale = scales[i]
            let linearOpacity = opacities[i]
            let rotXYZW = rotations[i]

            var sh0 = sh0List[i]
            if isLinearColorSpace {
                // Convert linear BT.709 base color back to sRGB-based SH0 used by SplatStereo
                let linRGB = simd_clamp(SIMD3<Float>(repeating: 0.5) + SplatPoint.Color.SH_C0 * sh0, .zero, .one)
                let srgb = SIMD3<Float>(
                    linearToSRGB(linRGB.x),
                    linearToSRGB(linRGB.y),
                    linearToSRGB(linRGB.z)
                )
                sh0 = (srgb - 0.5) * SplatPoint.Color.INV_SH_C0
            }

            let color: SplatPoint.Color
            if higherCount > 0 {
                var coeffs = [SIMD3<Float>]()
                coeffs.reserveCapacity(1 + higherCount)
                coeffs.append(sh0)
                for k in 0..<higherCount {
                    coeffs.append(higherSH[k][i])
                }
                color = .sphericalHarmonicFloat(coeffs)
            } else {
                color = .sphericalHarmonicFloat([sh0])
            }

            let logScale = SIMD3<Float>(
                logf(max(linearScale.x, 1e-10)),
                logf(max(linearScale.y, 1e-10)),
                logf(max(linearScale.z, 1e-10))
            )

            points.append(SplatPoint(
                position: pos,
                color: color,
                opacity: .linearFloat(linearOpacity),
                scale: .exponent(logScale),
                rotation: simd_quatf(vector: rotXYZW)
            ))
        }

        if !inst.worldTransform.isIdentity {
            applyNodeTransform(inst.worldTransform, to: &points)
        }

        let gltfCoord = options.gltfCoordinateConvention.splatCoordinateSystem
        let converter = SplatCoordinateConverter(from: gltfCoord, to: options.targetCoordinateSystem)
        if !converter.isIdentity {
            convertPointsInPlace(&points, using: converter)
        }

        return points
    }

    // MARK: - Accessor Readers & Strict Bounds / Type Validation

    private static func requireAttribute(_ semantic: String, in primitive: GLTFPrimitiveJSON) throws -> Int {
        guard let idx = primitive.attributes[semantic] else {
            throw GLTFGaussianSplatError.missingRequiredAttribute(semantic)
        }
        return idx
    }

    private struct SHAttributeLayout {
        let degree: Int
        let higherOrderAccessorIndices: [(String, Int)]
    }

    private static func validateSHAttributes(in primitive: GLTFPrimitiveJSON) throws -> SHAttributeLayout {
        let attrs = primitive.attributes
        let degCounts: [(degree: Int, count: Int)] = [(1, 3), (2, 5), (3, 7)]
        var presentDegrees: [Int: [(String, Int)]] = [:]

        for (deg, expectedCount) in degCounts {
            var found: [(String, Int)] = []
            for idx in 0..<expectedCount {
                let name = GLTFGaussianSplatConstants.shAttributeName(degree: deg, index: idx)
                if let accIdx = attrs[name] {
                    found.append((name, accIdx))
                }
            }
            if !found.isEmpty && found.count != expectedCount {
                throw GLTFGaussianSplatError.incompleteSphericalHarmonics(
                    "Degree \(deg) requires all \(expectedCount) coefficients, found \(found.count)"
                )
            }
            if found.count == expectedCount {
                presentDegrees[deg] = found
            }
        }

        // Check for out-of-range extra coefficients or skipped lower degrees
        let maxDeg = presentDegrees.keys.max() ?? 0
        if maxDeg > 0 {
            for deg in 1...maxDeg where presentDegrees[deg] == nil {
                throw GLTFGaussianSplatError.incompleteSphericalHarmonics(
                    "SH degree \(maxDeg) is present but lower degree \(deg) is missing"
                )
            }
        }

        var ordered: [(String, Int)] = []
        if maxDeg > 0 {
            for deg in 1...maxDeg {
                ordered.append(contentsOf: presentDegrees[deg] ?? [])
            }
        }
        return SHAttributeLayout(degree: maxDeg, higherOrderAccessorIndices: ordered)
    }

    private static func getAccessor(_ index: Int, in document: GLTFDocumentJSON) throws -> GLTFAccessorJSON {
        guard let accessors = document.accessors, index >= 0, index < accessors.count else {
            throw GLTFGaussianSplatError.invalidBufferReference("Accessor index \(index) out of range")
        }
        return accessors[index]
    }

    private static func extractBufferViewData(
        bufferViewIndex: Int,
        document: GLTFDocumentJSON,
        buffers: [Data]
    ) throws -> Data {
        guard let bufferViews = document.bufferViews, bufferViewIndex >= 0, bufferViewIndex < bufferViews.count else {
            throw GLTFGaussianSplatError.invalidBufferReference("bufferView index \(bufferViewIndex) out of range")
        }
        let bv = bufferViews[bufferViewIndex]
        guard bv.buffer >= 0, bv.buffer < buffers.count else {
            throw GLTFGaussianSplatError.invalidBufferReference("buffer index \(bv.buffer) out of range")
        }
        let buf = buffers[bv.buffer]
        let offset = bv.byteOffset ?? 0
        let length = bv.byteLength
        guard offset >= 0, length >= 0 else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("Negative bufferView offset/length")
        }
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow, end <= buf.count else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("bufferView \(bufferViewIndex) exceeds buffer size (\(offset)+\(length) > \(buf.count))")
        }
        return buf.subdata(in: offset..<end)
    }

    private struct ResolvedAccessorSpan {
        let buffer: Data
        let startOffset: Int
        let stride: Int
        let count: Int
        let componentType: Int
        let normalized: Bool
    }

    private static func resolveAccessorSpan(
        accessorIndex: Int,
        attributeName: String,
        expectedType: String,
        expectedCount: Int,
        allowedComponentTypes: Set<Int>,
        document: GLTFDocumentJSON,
        buffers: [Data]
    ) throws -> ResolvedAccessorSpan {
        let acc = try getAccessor(accessorIndex, in: document)
        if acc.sparse != nil {
            throw GLTFGaussianSplatError.unsupportedSparseAccessor(accessorIndex)
        }
        guard acc.count == expectedCount else {
            throw GLTFGaussianSplatError.accessorCountMismatch(expected: expectedCount, actual: acc.count)
        }
        guard acc.type == expectedType,
              allowedComponentTypes.contains(acc.componentType),
              let compSize = GLTFGaussianSplatConstants.componentByteSize(acc.componentType),
              let compCount = GLTFGaussianSplatConstants.accessorComponentCount(acc.type) else {
            throw GLTFGaussianSplatError.unsupportedAccessorType(
                attribute: attributeName,
                type: acc.type,
                componentType: acc.componentType
            )
        }
        guard let bvIdx = acc.bufferView,
              let bufferViews = document.bufferViews,
              bvIdx >= 0, bvIdx < bufferViews.count else {
            throw GLTFGaussianSplatError.invalidBufferReference("Accessor \(accessorIndex) (\(attributeName)) missing valid bufferView")
        }
        let bv = bufferViews[bvIdx]
        guard bv.buffer >= 0, bv.buffer < buffers.count else {
            throw GLTFGaussianSplatError.invalidBufferReference("bufferView \(bvIdx) references invalid buffer \(bv.buffer)")
        }

        let elemSize = compSize * compCount
        let stride = bv.byteStride ?? elemSize
        guard stride >= elemSize else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("bufferView \(bvIdx) byteStride (\(stride)) < elementSize (\(elemSize))")
        }

        let bvOffset = bv.byteOffset ?? 0
        let bvLength = bv.byteLength
        let accOffset = acc.byteOffset ?? 0
        guard bvOffset >= 0, bvLength >= 0, accOffset >= 0 else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("Negative offset/length on accessor \(accessorIndex)")
        }

        // Strict overflow-checked span math: accOffset + (count - 1) * stride + elemSize <= bvLength
        let (lastElemOffset, mulOv) = (acc.count - 1).multipliedReportingOverflow(by: stride)
        guard !mulOv else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("Integer overflow computing accessor \(accessorIndex) span")
        }
        let (neededEndInBV0, addOv1) = accOffset.addingReportingOverflow(lastElemOffset)
        let (neededEndInBV, addOv2) = neededEndInBV0.addingReportingOverflow(elemSize)
        guard !addOv1, !addOv2, neededEndInBV <= bvLength else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("Accessor \(accessorIndex) (\(attributeName)) exceeds bufferView byteLength (\(bvLength))")
        }

        let (startOffset, addOv3) = bvOffset.addingReportingOverflow(accOffset)
        let (bvEnd, addOv4) = bvOffset.addingReportingOverflow(bvLength)
        let buf = buffers[bv.buffer]
        guard !addOv3, !addOv4, bvEnd <= buf.count else {
            throw GLTFGaussianSplatError.outOfBoundsAccess("bufferView \(bvIdx) exceeds backing buffer length (\(buf.count))")
        }

        return ResolvedAccessorSpan(
            buffer: buf,
            startOffset: startOffset,
            stride: stride,
            count: acc.count,
            componentType: acc.componentType,
            normalized: acc.normalized ?? false
        )
    }

    private static func readVec3Float(
        accessorIndex: Int,
        attributeName: String,
        expectedCount: Int,
        allowedComponentTypes: Set<Int>,
        document: GLTFDocumentJSON,
        buffers: [Data]
    ) throws -> [SIMD3<Float>] {
        let span = try resolveAccessorSpan(
            accessorIndex: accessorIndex,
            attributeName: attributeName,
            expectedType: "VEC3",
            expectedCount: expectedCount,
            allowedComponentTypes: allowedComponentTypes,
            document: document,
            buffers: buffers
        )

        var result = [SIMD3<Float>]()
        result.reserveCapacity(span.count)

        try span.buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<span.count {
                let p = base.advanced(by: span.startOffset + i * span.stride)
                let x = readFloat32LE(p, offset: 0)
                let y = readFloat32LE(p, offset: 4)
                let z = readFloat32LE(p, offset: 8)
                guard x.isFinite && y.isFinite && z.isFinite else {
                    throw GLTFGaussianSplatError.nonFiniteValue("\(attributeName)[\(i)]")
                }
                result.append(SIMD3<Float>(x, y, z))
            }
        }
        return result
    }

    private static func readVec4Quaternion(
        accessorIndex: Int,
        attributeName: String,
        expectedCount: Int,
        document: GLTFDocumentJSON,
        buffers: [Data]
    ) throws -> [SIMD4<Float>] {
        let span = try resolveAccessorSpan(
            accessorIndex: accessorIndex,
            attributeName: attributeName,
            expectedType: "VEC4",
            expectedCount: expectedCount,
            allowedComponentTypes: [
                GLTFGaussianSplatConstants.componentTypeFloat,
                GLTFGaussianSplatConstants.componentTypeByte,
                GLTFGaussianSplatConstants.componentTypeShort
            ],
            document: document,
            buffers: buffers
        )

        if span.componentType != GLTFGaussianSplatConstants.componentTypeFloat && !span.normalized {
            throw GLTFGaussianSplatError.unsupportedAccessorType(
                attribute: attributeName,
                type: "VEC4",
                componentType: span.componentType
            )
        }

        var result = [SIMD4<Float>]()
        result.reserveCapacity(span.count)

        try span.buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<span.count {
                let p = base.advanced(by: span.startOffset + i * span.stride)
                let q: SIMD4<Float>
                switch span.componentType {
                case GLTFGaussianSplatConstants.componentTypeFloat:
                    q = SIMD4<Float>(
                        readFloat32LE(p, offset: 0),
                        readFloat32LE(p, offset: 4),
                        readFloat32LE(p, offset: 8),
                        readFloat32LE(p, offset: 12)
                    )
                case GLTFGaussianSplatConstants.componentTypeByte:
                    let ptr = p.assumingMemoryBound(to: Int8.self)
                    q = SIMD4<Float>(
                        max(Float(ptr[0]) / 127.0, -1.0),
                        max(Float(ptr[1]) / 127.0, -1.0),
                        max(Float(ptr[2]) / 127.0, -1.0),
                        max(Float(ptr[3]) / 127.0, -1.0)
                    )
                case GLTFGaussianSplatConstants.componentTypeShort:
                    q = SIMD4<Float>(
                        max(Float(readInt16LE(p, offset: 0)) / 32767.0, -1.0),
                        max(Float(readInt16LE(p, offset: 2)) / 32767.0, -1.0),
                        max(Float(readInt16LE(p, offset: 4)) / 32767.0, -1.0),
                        max(Float(readInt16LE(p, offset: 6)) / 32767.0, -1.0)
                    )
                default:
                    throw GLTFGaussianSplatError.unsupportedAccessorType(attribute: attributeName, type: "VEC4", componentType: span.componentType)
                }

                guard q.x.isFinite && q.y.isFinite && q.z.isFinite && q.w.isFinite else {
                    throw GLTFGaussianSplatError.nonFiniteValue("\(attributeName)[\(i)]")
                }
                let lenSq = simd_length_squared(q)
                guard lenSq > 1e-12 else {
                    throw GLTFGaussianSplatError.invalidAttributeValue("Zero-length quaternion at \(attributeName)[\(i)]")
                }
                result.append(q / sqrtf(lenSq))
            }
        }
        return result
    }

    private static func readVec3Scale(
        accessorIndex: Int,
        attributeName: String,
        expectedCount: Int,
        document: GLTFDocumentJSON,
        buffers: [Data]
    ) throws -> [SIMD3<Float>] {
        let span = try resolveAccessorSpan(
            accessorIndex: accessorIndex,
            attributeName: attributeName,
            expectedType: "VEC3",
            expectedCount: expectedCount,
            allowedComponentTypes: [
                GLTFGaussianSplatConstants.componentTypeFloat,
                GLTFGaussianSplatConstants.componentTypeUnsignedByte,
                GLTFGaussianSplatConstants.componentTypeUnsignedShort
            ],
            document: document,
            buffers: buffers
        )

        var result = [SIMD3<Float>]()
        result.reserveCapacity(span.count)

        try span.buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<span.count {
                let p = base.advanced(by: span.startOffset + i * span.stride)
                let s: SIMD3<Float>
                switch span.componentType {
                case GLTFGaussianSplatConstants.componentTypeFloat:
                    s = SIMD3<Float>(
                        readFloat32LE(p, offset: 0),
                        readFloat32LE(p, offset: 4),
                        readFloat32LE(p, offset: 8)
                    )
                case GLTFGaussianSplatConstants.componentTypeUnsignedByte:
                    let ptr = p.assumingMemoryBound(to: UInt8.self)
                    let denom: Float = span.normalized ? 255.0 : 1.0
                    s = SIMD3<Float>(Float(ptr[0]) / denom, Float(ptr[1]) / denom, Float(ptr[2]) / denom)
                case GLTFGaussianSplatConstants.componentTypeUnsignedShort:
                    let denom: Float = span.normalized ? 65535.0 : 1.0
                    s = SIMD3<Float>(
                        Float(readUInt16LE(p, offset: 0)) / denom,
                        Float(readUInt16LE(p, offset: 2)) / denom,
                        Float(readUInt16LE(p, offset: 4)) / denom
                    )
                default:
                    throw GLTFGaussianSplatError.unsupportedAccessorType(attribute: attributeName, type: "VEC3", componentType: span.componentType)
                }

                guard s.x.isFinite && s.y.isFinite && s.z.isFinite else {
                    throw GLTFGaussianSplatError.nonFiniteValue("\(attributeName)[\(i)]")
                }
                guard s.x >= 0 && s.y >= 0 && s.z >= 0 else {
                    throw GLTFGaussianSplatError.invalidAttributeValue("Negative linear scale at \(attributeName)[\(i)]: \(s)")
                }
                result.append(s)
            }
        }
        return result
    }

    private static func readScalarOpacity(
        accessorIndex: Int,
        attributeName: String,
        expectedCount: Int,
        document: GLTFDocumentJSON,
        buffers: [Data]
    ) throws -> [Float] {
        let span = try resolveAccessorSpan(
            accessorIndex: accessorIndex,
            attributeName: attributeName,
            expectedType: "SCALAR",
            expectedCount: expectedCount,
            allowedComponentTypes: [
                GLTFGaussianSplatConstants.componentTypeFloat,
                GLTFGaussianSplatConstants.componentTypeUnsignedByte,
                GLTFGaussianSplatConstants.componentTypeUnsignedShort
            ],
            document: document,
            buffers: buffers
        )

        if span.componentType != GLTFGaussianSplatConstants.componentTypeFloat && !span.normalized {
            throw GLTFGaussianSplatError.unsupportedAccessorType(
                attribute: attributeName,
                type: "SCALAR",
                componentType: span.componentType
            )
        }

        var result = [Float]()
        result.reserveCapacity(span.count)

        try span.buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<span.count {
                let p = base.advanced(by: span.startOffset + i * span.stride)
                let val: Float
                switch span.componentType {
                case GLTFGaussianSplatConstants.componentTypeFloat:
                    val = readFloat32LE(p, offset: 0)
                case GLTFGaussianSplatConstants.componentTypeUnsignedByte:
                    val = Float(p.assumingMemoryBound(to: UInt8.self).pointee) / 255.0
                case GLTFGaussianSplatConstants.componentTypeUnsignedShort:
                    val = Float(readUInt16LE(p, offset: 0)) / 65535.0
                default:
                    throw GLTFGaussianSplatError.unsupportedAccessorType(attribute: attributeName, type: "SCALAR", componentType: span.componentType)
                }

                guard val.isFinite else {
                    throw GLTFGaussianSplatError.nonFiniteValue("\(attributeName)[\(i)]")
                }
                guard val >= -1e-5 && val <= 1.0 + 1e-5 else {
                    throw GLTFGaussianSplatError.invalidAttributeValue("Opacity out of [0, 1] at \(attributeName)[\(i)]: \(val)")
                }
                result.append(min(max(val, 0.0), 1.0))
            }
        }
        return result
    }

    // MARK: - Node Transform Decomposition & Coordinate Conversion

    private static func buildLocalMatrix(for node: GLTFNodeJSON) throws -> simd_double4x4 {
        if let m = node.matrix {
            guard m.count == 16 else {
                throw GLTFGaussianSplatError.invalidNodeTransform("Node matrix must have 16 elements")
            }
            for v in m where !v.isFinite {
                throw GLTFGaussianSplatError.nonFiniteValue("node.matrix")
            }
            // glTF stores 4×4 matrices in column-major order (same as simd_double4x4)
            return simd_double4x4(columns: (
                SIMD4<Double>(m[0], m[1], m[2], m[3]),
                SIMD4<Double>(m[4], m[5], m[6], m[7]),
                SIMD4<Double>(m[8], m[9], m[10], m[11]),
                SIMD4<Double>(m[12], m[13], m[14], m[15])
            ))
        }

        var t = SIMD3<Double>(0, 0, 0)
        if let tr = node.translation {
            guard tr.count == 3, tr.allSatisfy(\.isFinite) else {
                throw GLTFGaussianSplatError.invalidNodeTransform("Invalid node.translation")
            }
            t = SIMD3<Double>(tr[0], tr[1], tr[2])
        }

        var q = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        if let rot = node.rotation {
            guard rot.count == 4, rot.allSatisfy(\.isFinite) else {
                throw GLTFGaussianSplatError.invalidNodeTransform("Invalid node.rotation")
            }
            let v = SIMD4<Double>(rot[0], rot[1], rot[2], rot[3])
            guard simd_length_squared(v) > 1e-12 else {
                throw GLTFGaussianSplatError.invalidNodeTransform("Zero-length node.rotation quaternion")
            }
            q = simd_quatd(vector: simd_normalize(v))
        }

        var s = SIMD3<Double>(1, 1, 1)
        if let sc = node.scale {
            guard sc.count == 3, sc.allSatisfy(\.isFinite) else {
                throw GLTFGaussianSplatError.invalidNodeTransform("Invalid node.scale")
            }
            s = SIMD3<Double>(sc[0], sc[1], sc[2])
        }

        let rMat = simd_double3x3(q)
        let c0 = rMat.columns.0 * s.x
        let c1 = rMat.columns.1 * s.y
        let c2 = rMat.columns.2 * s.z
        return simd_double4x4(columns: (
            SIMD4<Double>(c0.x, c0.y, c0.z, 0),
            SIMD4<Double>(c1.x, c1.y, c1.z, 0),
            SIMD4<Double>(c2.x, c2.y, c2.z, 0),
            SIMD4<Double>(t.x, t.y, t.z, 1)
        ))
    }

    private static func decomposeAndValidateNodeTransform(_ m: simd_double4x4) throws -> DecomposedTransform {
        // Fast identity check
        var maxDiff: Double = 0
        for col in 0..<4 {
            for row in 0..<4 {
                let expected: Double = (col == row) ? 1.0 : 0.0
                maxDiff = max(maxDiff, abs(m[col][row] - expected))
            }
        }
        if maxDiff < 1e-6 {
            return .identity
        }

        // Validate last row is (0, 0, 0, 1)
        if abs(m[0][3]) > 1e-5 || abs(m[1][3]) > 1e-5 || abs(m[2][3]) > 1e-5 || abs(m[3][3] - 1.0) > 1e-5 {
            throw GLTFGaussianSplatError.invalidNodeTransform("Bottom row of node matrix must be (0, 0, 0, 1)")
        }

        let col0 = SIMD3<Double>(m[0][0], m[0][1], m[0][2])
        let col1 = SIMD3<Double>(m[1][0], m[1][1], m[1][2])
        let col2 = SIMD3<Double>(m[2][0], m[2][1], m[2][2])
        let sx = simd_length(col0)
        let sy = simd_length(col1)
        let sz = simd_length(col2)
        guard sx.isFinite && sy.isFinite && sz.isFinite && sx > 1e-7 && sy > 1e-7 && sz > 1e-7 else {
            throw GLTFGaussianSplatError.invalidNodeTransform("Node transform has degenerate or non-positive column scale")
        }

        let r3d = simd_double3x3(columns: (col0 / sx, col1 / sy, col2 / sz))
        let det = simd_determinant(r3d)
        guard det.isFinite && abs(det - 1.0) < 1e-2 else {
            throw GLTFGaussianSplatError.invalidNodeTransform("Node transform determinant (\(det)) is not +1 (negative scale/reflection is invalid)")
        }
        guard abs(simd_dot(r3d.columns.0, r3d.columns.1)) < 1e-2,
              abs(simd_dot(r3d.columns.1, r3d.columns.2)) < 1e-2,
              abs(simd_dot(r3d.columns.2, r3d.columns.0)) < 1e-2 else {
            throw GLTFGaussianSplatError.invalidNodeTransform("Node transform contains non-orthogonal shear")
        }

        let r3f = simd_float3x3(columns: (
            SIMD3<Float>(Float(r3d.columns.0.x), Float(r3d.columns.0.y), Float(r3d.columns.0.z)),
            SIMD3<Float>(Float(r3d.columns.1.x), Float(r3d.columns.1.y), Float(r3d.columns.1.z)),
            SIMD3<Float>(Float(r3d.columns.2.x), Float(r3d.columns.2.y), Float(r3d.columns.2.z))
        ))
        let q = simd_normalize(simd_quatf(r3f))
        let m4f = simd_float4x4(columns: (
            SIMD4<Float>(Float(m[0][0]), Float(m[0][1]), Float(m[0][2]), Float(m[0][3])),
            SIMD4<Float>(Float(m[1][0]), Float(m[1][1]), Float(m[1][2]), Float(m[1][3])),
            SIMD4<Float>(Float(m[2][0]), Float(m[2][1]), Float(m[2][2]), Float(m[2][3])),
            SIMD4<Float>(Float(m[3][0]), Float(m[3][1]), Float(m[3][2]), Float(m[3][3]))
        ))

        return DecomposedTransform(
            isIdentity: false,
            matrix: m4f,
            translation: SIMD3<Float>(Float(m[3][0]), Float(m[3][1]), Float(m[3][2])),
            rotation: q,
            scale: SIMD3<Float>(Float(sx), Float(sy), Float(sz)),
            rotationMatrix3x3: r3f
        )
    }

    private static func applyNodeTransform(_ transform: DecomposedTransform, to points: inout [SplatPoint]) {
        let logNodeScale = SIMD3<Float>(logf(transform.scale.x), logf(transform.scale.y), logf(transform.scale.z))
        let nodeRot = transform.rotation
        let m = transform.matrix

        for i in 0..<points.count {
            let p = points[i].position
            let tp = m * SIMD4<Float>(p.x, p.y, p.z, 1.0)
            points[i].position = SIMD3<Float>(tp.x, tp.y, tp.z)
            points[i].scale = .exponent(points[i].scale.asExponent + logNodeScale)
            points[i].rotation = simd_normalize(nodeRot * points[i].rotation)
        }
    }

    private static func convertPointsInPlace(_ points: inout [SplatPoint], using converter: SplatCoordinateConverter) {
        var shR: [Float] = []
        var shG: [Float] = []
        var shB: [Float] = []

        for i in 0..<points.count {
            points[i].position = converter.convertPosition(points[i].position)
            points[i].rotation = converter.convertQuaternion(points[i].rotation)

            let deg = Int(points[i].color.shDegree.rawValue)
            if deg > 0 {
                var coeffs = points[i].color.asSphericalHarmonicFloat
                let shDim = coeffs.count - 1
                if shR.count < shDim {
                    shR = [Float](repeating: 0, count: shDim)
                    shG = [Float](repeating: 0, count: shDim)
                    shB = [Float](repeating: 0, count: shDim)
                }
                for k in 0..<shDim {
                    shR[k] = coeffs[k + 1].x
                    shG[k] = coeffs[k + 1].y
                    shB[k] = coeffs[k + 1].z
                }
                shR.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: deg) }
                shG.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: deg) }
                shB.withUnsafeMutableBufferPointer { converter.convertSHChannelInPlace($0, shDegree: deg) }
                for k in 0..<shDim {
                    coeffs[k + 1] = SIMD3<Float>(shR[k], shG[k], shB[k])
                }
                points[i].color = .sphericalHarmonicFloat(coeffs)
            }
        }
    }

    // MARK: - Primitive Little-Endian & Color Helpers

    @inline(__always)
    private static func readFloat32LE(_ base: UnsafeRawPointer, offset: Int) -> Float {
        let bits = base.advanced(by: offset).loadUnaligned(as: UInt32.self).littleEndian
        return Float(bitPattern: bits)
    }

    @inline(__always)
    private static func readUInt16LE(_ base: UnsafeRawPointer, offset: Int) -> UInt16 {
        base.advanced(by: offset).loadUnaligned(as: UInt16.self).littleEndian
    }

    @inline(__always)
    private static func readInt16LE(_ base: UnsafeRawPointer, offset: Int) -> Int16 {
        base.advanced(by: offset).loadUnaligned(as: Int16.self).littleEndian
    }

    @inline(__always)
    private static func linearToSRGB(_ v: Float) -> Float {
        v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1.0 / 2.4) - 0.055
    }
}
