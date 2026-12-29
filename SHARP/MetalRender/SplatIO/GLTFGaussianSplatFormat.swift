import Foundation
import simd

/// Errors thrown while reading or writing glTF 2.0 / GLB 3D Gaussian Splatting assets
/// (`KHR_gaussian_splatting` and SPZ compression sub-extensions).
public enum GLTFGaussianSplatError: Error, LocalizedError, Equatable, Sendable {
    case invalidGLBMagic
    case unsupportedGLBVersion(UInt32)
    case invalidGLBLength(declared: Int, actual: Int)
    case invalidChunkLayout(String)
    case missingJSONChunk
    case invalidJSON(String)
    case unsupportedGLTFVersion(String)
    case missingGaussianSplatPrimitive
    case unsupportedPrimitiveMode(Int)
    case unsupportedExtension(String)
    case missingRequiredAttribute(String)
    case incompleteSphericalHarmonics(String)
    case unsupportedAccessorType(attribute: String, type: String, componentType: Int)
    case unsupportedSparseAccessor(Int)
    case accessorCountMismatch(expected: Int, actual: Int)
    case invalidPointCount(Int)
    case invalidBufferReference(String)
    case outOfBoundsAccess(String)
    case unsafeExternalURI(String)
    case unsupportedRemoteURI(String)
    case invalidNodeTransform(String)
    case nonFiniteValue(String)
    case invalidAttributeValue(String)
    case emptyPointCloud

    public var errorDescription: String? {
        switch self {
        case .invalidGLBMagic:
            return "Invalid GLB magic bytes (expected 0x46546C67 / 'glTF')."
        case let .unsupportedGLBVersion(v):
            return "Unsupported GLB container version: \(v) (expected 2)."
        case let .invalidGLBLength(declared, actual):
            return "GLB declared length (\(declared) B) does not match file size (\(actual) B)."
        case let .invalidChunkLayout(msg):
            return "Invalid GLB chunk layout: \(msg)"
        case .missingJSONChunk:
            return "GLB container does not begin with a JSON chunk."
        case let .invalidJSON(msg):
            return "Invalid glTF JSON payload: \(msg)"
        case let .unsupportedGLTFVersion(v):
            return "Unsupported glTF asset version: \(v) (expected 2.x)."
        case .missingGaussianSplatPrimitive:
            return "No mesh primitive with KHR_gaussian_splatting extension found."
        case let .unsupportedPrimitiveMode(mode):
            return "KHR_gaussian_splatting primitive mode must be 0 (POINTS), got \(mode)."
        case let .unsupportedExtension(msg):
            return "Unsupported glTF extension configuration: \(msg)"
        case let .missingRequiredAttribute(attr):
            return "Missing required KHR_gaussian_splatting attribute: \(attr)."
        case let .incompleteSphericalHarmonics(msg):
            return "Incomplete spherical harmonics definition: \(msg)"
        case let .unsupportedAccessorType(attr, type, comp):
            return "Unsupported accessor type for \(attr): type=\(type), componentType=\(comp)."
        case let .unsupportedSparseAccessor(idx):
            return "Sparse accessor (index \(idx)) is not supported for Gaussian splats."
        case let .accessorCountMismatch(expected, actual):
            return "Accessor count mismatch (expected \(expected), got \(actual))."
        case let .invalidPointCount(count):
            return "Invalid Gaussian splat point count: \(count)."
        case let .invalidBufferReference(msg):
            return "Invalid buffer / bufferView reference: \(msg)"
        case let .outOfBoundsAccess(msg):
            return "Out-of-bounds glTF buffer access: \(msg)"
        case let .unsafeExternalURI(uri):
            return "Rejected unsafe external glTF buffer URI: \(uri)"
        case let .unsupportedRemoteURI(uri):
            return "Remote glTF buffer URI is not permitted: \(uri)"
        case let .invalidNodeTransform(msg):
            return "Invalid non-decomposable or negative-scale glTF node transform: \(msg)"
        case let .nonFiniteValue(msg):
            return "Non-finite floating-point value (NaN/Inf) encountered: \(msg)"
        case let .invalidAttributeValue(msg):
            return "Invalid Gaussian attribute value: \(msg)"
        case .emptyPointCloud:
            return "Cannot encode an empty Gaussian point cloud to glTF/GLB."
        }
    }
}

/// Constants defined by glTF 2.0, `KHR_gaussian_splatting`, and SPZ compression sub-extensions.
public enum GLTFGaussianSplatConstants {
    public static let glbMagic: UInt32 = 0x4654_6C67       // "glTF" LE
    public static let glbVersion: UInt32 = 2
    public static let glbHeaderSize: Int = 12
    public static let glbChunkHeaderSize: Int = 8
    public static let chunkTypeJSON: UInt32 = 0x4E4F_534A  // "JSON" LE
    public static let chunkTypeBIN: UInt32 = 0x004E_4942   // "BIN\0" LE

    public static let baseExtensionName = "KHR_gaussian_splatting"
    /// Khronos PR #2531 active draft extension name (nested under KHR_gaussian_splatting.extensions).
    public static let spz2ExtensionName = "KHR_gaussian_splatting_compression_spz_2"
    /// Companion / unversioned SPZ compression extension name (read-compatible & optional output).
    public static let spzExtensionName = "KHR_gaussian_splatting_compression_spz"

    public static let kernelEllipse = "ellipse"
    /// Official ASWF CIF display-referred BT.709 sRGB identifier in ratified KHR_gaussian_splatting.
    public static let colorSpaceSRGBRec709 = "srgb_rec709_display"
    public static let colorSpaceLinearRec709 = "lin_rec709_display"
    public static let projectionPerspective = "perspective"
    public static let sortingCameraDistance = "cameraDistance"

    // glTF 2.0 bufferView target codes
    public static let bufferViewTargetArrayBuffer: Int = 34962 // ARRAY_BUFFER

    // glTF 2.0 componentType codes
    public static let componentTypeByte: Int = 5120           // Int8
    public static let componentTypeUnsignedByte: Int = 5121   // UInt8
    public static let componentTypeShort: Int = 5122          // Int16
    public static let componentTypeUnsignedShort: Int = 5123  // UInt16
    public static let componentTypeUnsignedInt: Int = 5125    // UInt32
    public static let componentTypeFloat: Int = 5126          // Float32

    // Attribute semantics
    public static let attrPosition = "POSITION"
    public static let attrColor0 = "COLOR_0"
    public static let attrRotation = "KHR_gaussian_splatting:ROTATION"
    public static let attrScale = "KHR_gaussian_splatting:SCALE"
    public static let attrOpacity = "KHR_gaussian_splatting:OPACITY"
    public static let attrSH0 = "KHR_gaussian_splatting:SH_DEGREE_0_COEF_0"

    /// Safety ceiling on point count to prevent runaway allocations from crafted headers.
    public static let maxAllowedPointCount: Int = 100_000_000

    public static func shAttributeName(degree: Int, index: Int) -> String {
        "KHR_gaussian_splatting:SH_DEGREE_\(degree)_COEF_\(index)"
    }

    public static func componentByteSize(_ componentType: Int) -> Int? {
        switch componentType {
        case componentTypeByte, componentTypeUnsignedByte: return 1
        case componentTypeShort, componentTypeUnsignedShort: return 2
        case componentTypeUnsignedInt, componentTypeFloat: return 4
        default: return nil
        }
    }

    public static func accessorComponentCount(_ type: String) -> Int? {
        switch type {
        case "SCALAR": return 1
        case "VEC2": return 2
        case "VEC3": return 3
        case "VEC4": return 4
        case "MAT2": return 4
        case "MAT3": return 9
        case "MAT4": return 16
        default: return nil
        }
    }
}

/// Extension identifier to emit when writing SPZ-compressed `.glb` assets.
public enum GLTFSPZExtensionFlavor: String, Sendable, Equatable {
    /// Khronos PR #2531 active draft (`KHR_gaussian_splatting_compression_spz_2`).
    case spz2 = "KHR_gaussian_splatting_compression_spz_2"
    /// Unversioned name (`KHR_gaussian_splatting_compression_spz`).
    case spz = "KHR_gaussian_splatting_compression_spz"
}

/// Coordinate system convention used inside glTF 2.0 Gaussian splat space.
public enum GLTFCoordinateConvention: Sendable, Equatable {
    /// Khronos PR #2531 & `nianticlabs/spz` glTF convention (Left-Up-Front; right-handed +Y up, +Z asset front).
    case luf
    /// OpenGL / Three.js camera-facing convention (Right-Up-Back; right-handed +Y up, -Z forward).
    case rub

    public var splatCoordinateSystem: SplatCoordinateSystem {
        switch self {
        case .luf: return .luf
        case .rub: return .rub
        }
    }
}

/// Compression mode for `.glb` output.
public enum GLTFGaussianSplatCompression: Sendable, Equatable {
    /// Uncompressed ratified `KHR_gaussian_splatting` float32 point primitive.
    case uncompressed
    /// SPZ-compressed binary payload inside a `bufferView` referenced by nested SPZ extension.
    case spz(version: UInt32 = SPZConstants.latestVersion, flavor: GLTFSPZExtensionFlavor = .spz2)
}

/// Options controlling `.glb` encoding.
public struct GLTFGaussianSplatWriteOptions: Sendable, Equatable {
    public var compression: GLTFGaussianSplatCompression
    public var sourceCoordinateSystem: SplatCoordinateSystem
    public var gltfCoordinateConvention: GLTFCoordinateConvention
    public var antialiased: Bool
    public var sh1Bits: UInt8
    public var shRestBits: UInt8
    public var zstdCompressionLevel: Int32
    public var generator: String

    public init(
        compression: GLTFGaussianSplatCompression = .spz(version: SPZConstants.latestVersion, flavor: .spz2),
        sourceCoordinateSystem: SplatCoordinateSystem = .rdf,
        gltfCoordinateConvention: GLTFCoordinateConvention = .luf,
        antialiased: Bool = false,
        sh1Bits: UInt8 = SPZConstants.defaultSH1Bits,
        shRestBits: UInt8 = SPZConstants.defaultSHRestBits,
        zstdCompressionLevel: Int32 = SPZConstants.defaultZstdCompressionLevel,
        generator: String = "SplatStereo"
    ) {
        self.compression = compression
        self.sourceCoordinateSystem = sourceCoordinateSystem
        self.gltfCoordinateConvention = gltfCoordinateConvention
        self.antialiased = antialiased
        self.sh1Bits = sh1Bits
        self.shRestBits = shRestBits
        self.zstdCompressionLevel = zstdCompressionLevel
        self.generator = generator
    }
}

/// Options controlling `.glb` / `.gltf` decoding.
public struct GLTFGaussianSplatReadOptions: Sendable, Equatable {
    public var targetCoordinateSystem: SplatCoordinateSystem
    public var gltfCoordinateConvention: GLTFCoordinateConvention

    public init(
        targetCoordinateSystem: SplatCoordinateSystem = .rdf,
        gltfCoordinateConvention: GLTFCoordinateConvention = .luf
    ) {
        self.targetCoordinateSystem = targetCoordinateSystem
        self.gltfCoordinateConvention = gltfCoordinateConvention
    }
}

/// Metadata summary extracted from a glTF / GLB Gaussian splat file.
public struct GLTFGaussianSplatMetadata: Sendable, Equatable {
    public let assetVersion: String
    public let generator: String?
    public let kernel: String
    public let colorSpace: String
    public let projection: String
    public let sortingMethod: String
    public let spzCompressionExtension: String?
    public let pointCount: Int
    public let shDegree: Int
}

// MARK: - Internal GLB Container & Secure URI Helpers

enum GLBContainer {
    struct ParsedGLB {
        let jsonData: Data
        let binData: Data?
    }

    static func isGLB(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return readUInt32LE(data, at: 0) == GLTFGaussianSplatConstants.glbMagic
    }

    static func parse(_ data: Data) throws -> ParsedGLB {
        guard data.count >= GLTFGaussianSplatConstants.glbHeaderSize else {
            throw GLTFGaussianSplatError.invalidGLBMagic
        }
        let magic = readUInt32LE(data, at: 0)
        guard magic == GLTFGaussianSplatConstants.glbMagic else {
            throw GLTFGaussianSplatError.invalidGLBMagic
        }
        let version = readUInt32LE(data, at: 4)
        guard version == GLTFGaussianSplatConstants.glbVersion else {
            throw GLTFGaussianSplatError.unsupportedGLBVersion(version)
        }
        let declaredLengthU32 = readUInt32LE(data, at: 8)
        let declaredLength = Int(declaredLengthU32)
        guard declaredLength == data.count else {
            throw GLTFGaussianSplatError.invalidGLBLength(declared: declaredLength, actual: data.count)
        }
        guard declaredLength % 4 == 0 else {
            throw GLTFGaussianSplatError.invalidChunkLayout("Total GLB length (\(declaredLength)) is not 4-byte aligned")
        }

        var cursor = GLTFGaussianSplatConstants.glbHeaderSize
        var jsonData: Data? = nil
        var binData: Data? = nil
        var chunkIndex = 0

        while cursor < data.count {
            guard cursor + GLTFGaussianSplatConstants.glbChunkHeaderSize <= data.count else {
                throw GLTFGaussianSplatError.invalidChunkLayout("Truncated chunk header at byte offset \(cursor)")
            }
            let chunkLenU32 = readUInt32LE(data, at: cursor)
            let chunkType = readUInt32LE(data, at: cursor + 4)
            cursor += GLTFGaussianSplatConstants.glbChunkHeaderSize

            let chunkLen = Int(chunkLenU32)
            guard chunkLen >= 0, chunkLen % 4 == 0 else {
                throw GLTFGaussianSplatError.invalidChunkLayout("Chunk \(chunkIndex) length (\(chunkLen)) is not 4-byte aligned")
            }
            guard chunkLen <= data.count - cursor else {
                throw GLTFGaussianSplatError.invalidChunkLayout("Chunk \(chunkIndex) extends past end of GLB (\(cursor) + \(chunkLen) > \(data.count))")
            }

            let slice = data.subdata(in: cursor..<(cursor + chunkLen))
            if chunkIndex == 0 {
                guard chunkType == GLTFGaussianSplatConstants.chunkTypeJSON else {
                    throw GLTFGaussianSplatError.missingJSONChunk
                }
                jsonData = slice
            } else if chunkType == GLTFGaussianSplatConstants.chunkTypeBIN {
                if binData == nil {
                    binData = slice
                }
            }
            cursor += chunkLen
            chunkIndex += 1
        }

        guard let finalJSON = jsonData, !finalJSON.isEmpty else {
            throw GLTFGaussianSplatError.missingJSONChunk
        }
        return ParsedGLB(jsonData: finalJSON, binData: binData)
    }

    static func pack(jsonData: Data, binData: Data?) -> Data {
        let jsonPad = (4 - (jsonData.count % 4)) % 4
        let paddedJSONLength = jsonData.count + jsonPad

        let binPad = binData.map { (4 - ($0.count % 4)) % 4 } ?? 0
        let paddedBINLength = (binData?.count ?? 0) + binPad
        let hasBIN = (binData != nil && !(binData?.isEmpty ?? true))

        let totalLength = GLTFGaussianSplatConstants.glbHeaderSize
            + GLTFGaussianSplatConstants.glbChunkHeaderSize + paddedJSONLength
            + (hasBIN ? (GLTFGaussianSplatConstants.glbChunkHeaderSize + paddedBINLength) : 0)

        var out = Data()
        out.reserveCapacity(totalLength)

        appendUInt32LE(GLTFGaussianSplatConstants.glbMagic, to: &out)
        appendUInt32LE(GLTFGaussianSplatConstants.glbVersion, to: &out)
        appendUInt32LE(UInt32(totalLength), to: &out)

        // JSON chunk (padded with 0x20 ASCII space per glTF 2.0 §4.4.3.2)
        appendUInt32LE(UInt32(paddedJSONLength), to: &out)
        appendUInt32LE(GLTFGaussianSplatConstants.chunkTypeJSON, to: &out)
        out.append(jsonData)
        if jsonPad > 0 {
            out.append(contentsOf: [UInt8](repeating: 0x20, count: jsonPad))
        }

        // BIN chunk (padded with 0x00 per glTF 2.0 §4.4.3.3)
        if hasBIN, let bin = binData {
            appendUInt32LE(UInt32(paddedBINLength), to: &out)
            appendUInt32LE(GLTFGaussianSplatConstants.chunkTypeBIN, to: &out)
            out.append(bin)
            if binPad > 0 {
                out.append(contentsOf: [UInt8](repeating: 0x00, count: binPad))
            }
        }
        return out
    }

    /// Safely resolves a glTF buffer URI: supports `data:...;base64,...` and same-directory relative files only.
    /// Rejects remote URLs, absolute paths, and `..` path traversal.
    static func resolveBufferURI(_ uri: String, baseDirectoryURL: URL?) throws -> Data {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GLTFGaussianSplatError.unsafeExternalURI(uri)
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("data:") {
            guard let commaIdx = trimmed.firstIndex(of: ",") else {
                throw GLTFGaussianSplatError.invalidBufferReference("Malformed data URI (missing comma)")
            }
            let meta = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<commaIdx].lowercased()
            let payloadStr = String(trimmed[trimmed.index(after: commaIdx)...])
            if meta.contains(";base64") {
                guard let decoded = Data(base64Encoded: payloadStr, options: .ignoreUnknownCharacters) else {
                    throw GLTFGaussianSplatError.invalidBufferReference("Invalid Base64 data URI")
                }
                return decoded
            } else {
                guard let unescaped = payloadStr.removingPercentEncoding,
                      let raw = unescaped.data(using: .utf8) else {
                    throw GLTFGaussianSplatError.invalidBufferReference("Invalid non-Base64 data URI")
                }
                return raw
            }
        }

        // Reject any URI scheme (http://, https://, file://, ftp://, etc.)
        if let colonRange = trimmed.range(of: ":") {
            let prefix = trimmed[..<colonRange.lowerBound]
            if !prefix.isEmpty && !prefix.contains("/") && !prefix.contains("\\") {
                throw GLTFGaussianSplatError.unsupportedRemoteURI(uri)
            }
        }

        // Decode percent escapes and validate path components strictly
        let decodedPath = trimmed.removingPercentEncoding ?? trimmed
        if decodedPath.hasPrefix("/") || decodedPath.hasPrefix("\\") || decodedPath.contains("\0") {
            throw GLTFGaussianSplatError.unsafeExternalURI(uri)
        }
        let normalizedSlashes = decodedPath.replacingOccurrences(of: "\\", with: "/")
        let segments = normalizedSlashes.split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments {
            if seg == ".." {
                throw GLTFGaussianSplatError.unsafeExternalURI(uri)
            }
        }

        guard let baseDir = baseDirectoryURL else {
            throw GLTFGaussianSplatError.invalidBufferReference("External buffer URI '\(uri)' requires a file-based .gltf URL")
        }
        let resolvedBase = baseDir.resolvingSymlinksInPath().standardizedFileURL
        let candidate = resolvedBase.appendingPathComponent(normalizedSlashes).resolvingSymlinksInPath().standardizedFileURL

        let basePath = resolvedBase.path.hasSuffix("/") ? resolvedBase.path : (resolvedBase.path + "/")
        guard candidate.path.hasPrefix(basePath) else {
            throw GLTFGaussianSplatError.unsafeExternalURI(uri)
        }

        do {
            return try Data(contentsOf: candidate, options: .mappedIfSafe)
        } catch {
            throw GLTFGaussianSplatError.invalidBufferReference("Failed to load external buffer '\(uri)': \(error.localizedDescription)")
        }
    }

    @inline(__always)
    static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    @inline(__always)
    static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

// MARK: - Internal glTF 2.0 JSON Decoding Models

struct GLTFDocumentJSON: Decodable {
    let asset: GLTFAssetJSON
    let scene: Int?
    let scenes: [GLTFSceneJSON]?
    let nodes: [GLTFNodeJSON]?
    let meshes: [GLTFMeshJSON]?
    let accessors: [GLTFAccessorJSON]?
    let bufferViews: [GLTFBufferViewJSON]?
    let buffers: [GLTFBufferJSON]?
    let extensionsUsed: [String]?
    let extensionsRequired: [String]?
}

struct GLTFAssetJSON: Decodable {
    let version: String
    let generator: String?
}

struct GLTFSceneJSON: Decodable {
    let nodes: [Int]?
}

struct GLTFNodeJSON: Decodable {
    let mesh: Int?
    let children: [Int]?
    let matrix: [Double]?
    let translation: [Double]?
    let rotation: [Double]?
    let scale: [Double]?
}

struct GLTFMeshJSON: Decodable {
    let primitives: [GLTFPrimitiveJSON]
}

struct GLTFPrimitiveJSON: Decodable {
    let attributes: [String: Int]
    let mode: Int?
    let extensions: GLTFPrimitiveExtensionsJSON?
}

struct GLTFPrimitiveExtensionsJSON: Decodable {
    let gaussianSplatting: GLTFKHRGaussianSplattingJSON?
    // Fallback compatibility: direct placement under primitive.extensions
    let directSPZ2: GLTFSPZCompressionJSON?
    let directSPZ: GLTFSPZCompressionJSON?

    enum CodingKeys: String, CodingKey {
        case gaussianSplatting = "KHR_gaussian_splatting"
        case directSPZ2 = "KHR_gaussian_splatting_compression_spz_2"
        case directSPZ = "KHR_gaussian_splatting_compression_spz"
    }
}

struct GLTFKHRGaussianSplattingJSON: Decodable {
    let kernel: String?
    let colorSpace: String?
    let projection: String?
    let sortingMethod: String?
    let extensions: GLTFGaussianSubExtensionsJSON?
}

struct GLTFGaussianSubExtensionsJSON: Decodable {
    let spz2: GLTFSPZCompressionJSON?
    let spz: GLTFSPZCompressionJSON?

    enum CodingKeys: String, CodingKey {
        case spz2 = "KHR_gaussian_splatting_compression_spz_2"
        case spz = "KHR_gaussian_splatting_compression_spz"
    }
}

struct GLTFSPZCompressionJSON: Decodable {
    let bufferView: Int
}

struct GLTFAccessorJSON: Decodable {
    let bufferView: Int?
    let byteOffset: Int?
    let componentType: Int
    let normalized: Bool?
    let count: Int
    let type: String
    let min: [Double]?
    let max: [Double]?
    let sparse: GLTFSparseStubJSON?
}

struct GLTFSparseStubJSON: Decodable {
    let count: Int?
}

struct GLTFBufferViewJSON: Decodable {
    let buffer: Int
    let byteOffset: Int?
    let byteLength: Int
    let byteStride: Int?
}

struct GLTFBufferJSON: Decodable {
    let uri: String?
    let byteLength: Int
}
