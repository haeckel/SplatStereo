import AppKit
import Foundation
import simd
import UniformTypeIdentifiers

// MARK: - 3DGS & Project UTType Definitions

public extension UTType {
    static var ply: UTType {
        UTType(filenameExtension: "ply", conformingTo: .data)
            ?? UTType("public.polygon-file-format")
            ?? .data
    }

    static var splat: UTType {
        UTType(filenameExtension: "splat", conformingTo: .data) ?? .data
    }

    static var spz: UTType {
        UTType(filenameExtension: "spz", conformingTo: .data)
            ?? UTType("com.gaussian.spz")
            ?? .data
    }

    static var ksplat: UTType {
        UTType(filenameExtension: "ksplat", conformingTo: .data) ?? .data
    }

    static var glb: UTType {
        UTType(filenameExtension: "glb", conformingTo: .data)
            ?? UTType("org.khronos.glb")
            ?? .data
    }

    static var gltf: UTType {
        UTType(filenameExtension: "gltf", conformingTo: .json)
            ?? UTType("org.khronos.gltf")
            ?? .json
    }

    static var ssplatProject: UTType {
        UTType("com.okano.splatstereo.project")
            ?? UTType(filenameExtension: "ssplat", conformingTo: .data)
            ?? .data
    }
}

public enum SplatOpenPanelMode: Sendable, Equatable {
    case model
    case project
    case all
}

private final class SplatOpenPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    private let mode: SplatOpenPanelMode

    init(mode: SplatOpenPanelMode) {
        self.mode = mode
        super.init()
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        SplatModelExporter.shouldEnableOpenPanelURL(url, mode: mode)
    }
}

// MARK: - Export Format & Error Definitions

public enum SplatExportFormat: Int, CaseIterable, Identifiable, Sendable {
    /// SPZ v4 (ZSTD parallel streams, smallest file size, default)
    case spzV4 = 0
    /// glTF 2.0 binary (.glb) with SPZ v4 compression (`KHR_gaussian_splatting_compression_spz_2`)
    case glbSPZv4 = 1
    /// glTF 2.0 binary (.glb) with SPZ v2 Gzip compression (PR #2531 compatibility)
    case glbSPZv2 = 2
    /// glTF 2.0 binary (.glb) uncompressed ratified `KHR_gaussian_splatting`
    case glbUncompressed = 3

    public var id: Int { rawValue }

    public var fileExtension: String {
        switch self {
        case .spzV4:
            return "spz"
        case .glbSPZv4, .glbSPZv2, .glbUncompressed:
            return "glb"
        }
    }

    public var utType: UTType {
        switch self {
        case .spzV4:
            return .spz
        case .glbSPZv4, .glbSPZv2, .glbUncompressed:
            return .glb
        }
    }

    public var localizationKey: String {
        switch self {
        case .spzV4:
            return "export_3dgs_format_spz_v4"
        case .glbSPZv4:
            return "export_3dgs_format_glb_spz_v4"
        case .glbSPZv2:
            return "export_3dgs_format_glb_spz_v2"
        case .glbUncompressed:
            return "export_3dgs_format_glb_uncompressed"
        }
    }

    public var localizedDisplayName: String {
        NSLocalizedString(localizationKey, comment: "")
    }

    public var spzEncodeOptions: SPZEncodeOptions? {
        switch self {
        case .spzV4:
            return SPZEncodeOptions(
                version: SPZConstants.latestVersion,
                sourceCoordinateSystem: .rdf
            )
        case .glbSPZv4, .glbSPZv2, .glbUncompressed:
            return nil
        }
    }

    public var gltfWriteOptions: GLTFGaussianSplatWriteOptions? {
        switch self {
        case .spzV4:
            return nil
        case .glbSPZv4:
            return GLTFGaussianSplatWriteOptions(
                compression: .spz(version: SPZConstants.latestVersion, flavor: .spz2),
                sourceCoordinateSystem: .rdf,
                gltfCoordinateConvention: .luf
            )
        case .glbSPZv2:
            return GLTFGaussianSplatWriteOptions(
                compression: .spz(version: 2, flavor: .spz2),
                sourceCoordinateSystem: .rdf,
                gltfCoordinateConvention: .luf
            )
        case .glbUncompressed:
            return GLTFGaussianSplatWriteOptions(
                compression: .uncompressed,
                sourceCoordinateSystem: .rdf,
                gltfCoordinateConvention: .luf
            )
        }
    }

    public func defaultFileName(forSourceURL sourceURL: URL) -> String {
        let base = sourceURL.deletingPathExtension().lastPathComponent
        let cleanBase = base.isEmpty ? "scene" : base
        return "\(cleanBase).\(fileExtension)"
    }
}

public enum SplatModelExportError: Error, LocalizedError, Equatable, Sendable {
    case sourceFileMissing(String)
    case unsupportedSourceFormat(String)
    case emptyScene

    public var errorDescription: String? {
        switch self {
        case let .sourceFileMissing(path):
            return String(format: NSLocalizedString("err_export_3dgs_source_missing %@", comment: ""), path)
        case let .unsupportedSourceFormat(ext):
            return String(format: NSLocalizedString("err_export_3dgs_unsupported_source %@", comment: ""), ext)
        case .emptyScene:
            return NSLocalizedString("err_export_3dgs_empty_scene", comment: "")
        }
    }
}

public struct SplatModelExportResult: Sendable, Equatable {
    public let sourceURL: URL
    public let destinationURL: URL
    public let format: SplatExportFormat
    public let pointCount: Int
    public let shDegree: Int
    public let outputByteCount: Int
}

// MARK: - 3DGS Model Exporter Service

public enum SplatModelExporter {
    public static let supported3DGSExtensions: Set<String> = [
        "ply", "splat", "spz", "ksplat", "glb", "gltf"
    ]

    public static let supportedProjectExtensions: Set<String> = [
        "ssplat", "json"
    ]

    public static let metalOnly3DGSExtensions: Set<String> = [
        "glb", "gltf"
    ]

    public static let supportedDropExtensions: Set<String> = [
        "ply", "splat", "spz", "ksplat", "glb", "gltf", "ssplat", "json", "splatstereo"
    ]

    public static var supportedModelContentTypes: [UTType] {
        var result: [UTType] = []
        var seen = Set<String>()
        for ext in ["ply", "splat", "spz", "ksplat", "glb", "gltf"] {
            let candidates = UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil)
            if candidates.isEmpty {
                if let fallback = UTType(filenameExtension: ext, conformingTo: .data),
                   seen.insert(fallback.identifier).inserted {
                    result.append(fallback)
                }
            } else {
                for t in candidates where seen.insert(t.identifier).inserted {
                    result.append(t)
                }
            }
        }
        return result
    }

    public static let supportedProjectContentTypes: [UTType] = [
        .json, .ssplatProject
    ]

    /// Extension-based enablement predicate for `NSOpenPanel` delegate filtering.
    /// Avoids LaunchServices UTI conflicts (e.g. `org.khronos.glb` vs `com.khronos.gltf-binary`,
    /// `com.gaussian.spz` vs `com.nianticlabs.spz`) while safely handling directories, packages,
    /// and symlinks.
    public static func shouldEnableOpenPanelURL(_ url: URL, mode: SplatOpenPanelMode) -> Bool {
        guard url.isFileURL else { return false }

        let resolved = url.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            return false
        }
        guard let rv = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else {
            return false
        }
        if rv.isPackage == true {
            return false
        }
        if rv.isDirectory == true {
            return true
        }

        let ext = resolved.pathExtension.lowercased()
        switch mode {
        case .model:
            return supported3DGSExtensions.contains(ext)
        case .project:
            return supportedProjectExtensions.contains(ext)
        case .all:
            return supported3DGSExtensions.contains(ext) || supportedProjectExtensions.contains(ext)
        }
    }

    /// Presents a unified `NSOpenPanel` using `allowedContentTypes = []` + `NSOpenSavePanelDelegate`
    /// so LaunchServices UTI mismatches across third-party apps never gray out valid 3DGS files.
    @MainActor
    public static func runOpenPanel(mode: SplatOpenPanelMode) -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = []

        let delegate = SplatOpenPanelDelegate(mode: mode)
        panel.delegate = delegate
        let response = withExtendedLifetime(delegate) {
            panel.runModal()
        }
        panel.delegate = nil
        return (response == .OK) ? panel.url : nil
    }

    public static func requiresMetalRenderer(for url: URL) -> Bool {
        metalOnly3DGSExtensions.contains(url.pathExtension.lowercased())
    }

    /// Reads a 3DGS model from `sourceURL` and writes it to `destinationURL` in `format`.
    /// Uses a zero-copy fast path for standard `binary_little_endian` PLY files (including SHARP/InfiniSplat
    /// outputs with trailing non-vertex elements and SH0–SH3) and falls back to `AutodetectSceneReader`.
    public static func export(
        from sourceURL: URL,
        to destinationURL: URL,
        format: SplatExportFormat
    ) async throws -> SplatModelExportResult {
        let srcAccessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if srcAccessed { sourceURL.stopAccessingSecurityScopedResource() } }

        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw SplatModelExportError.sourceFileMissing(sourceURL.lastPathComponent)
        }

        let sourceExt = sourceURL.pathExtension.lowercased()
        if sourceExt == "ksplat" {
            throw SplatModelExportError.unsupportedSourceFormat(".\(sourceExt)")
        }

        try Task.checkCancellation()
        let points = try await loadPoints(from: sourceURL)
        guard !points.isEmpty else {
            throw SplatModelExportError.emptyScene
        }

        try Task.checkCancellation()
        let encodedData: Data
        if let spzOpts = format.spzEncodeOptions {
            encodedData = try SPZSceneWriter.encode(points, options: spzOpts)
        } else if let gltfOpts = format.gltfWriteOptions {
            encodedData = try GLTFGaussianSplatWriter.encodeGLB(points, options: gltfOpts)
        } else {
            throw SplatModelExportError.unsupportedSourceFormat(format.fileExtension)
        }

        try Task.checkCancellation()
        let dstAccessed = destinationURL.startAccessingSecurityScopedResource()
        defer { if dstAccessed { destinationURL.stopAccessingSecurityScopedResource() } }
        try encodedData.write(to: destinationURL, options: .atomic)

        var maxDegree = 0
        for pt in points {
            let d = Int(pt.color.shDegree.rawValue)
            if d > maxDegree { maxDegree = d }
            if maxDegree == 3 { break }
        }

        return SplatModelExportResult(
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            format: format,
            pointCount: points.count,
            shDegree: maxDegree,
            outputByteCount: encodedData.count
        )
    }

    public static func loadPoints(from sourceURL: URL) async throws -> [SplatPoint] {
        if sourceURL.pathExtension.lowercased() == "ply",
           let fastPoints = tryFastReadBinaryPLY(from: sourceURL) {
            return fastPoints
        }
        let reader = try AutodetectSceneReader(sourceURL)
        return try await reader.readAll()
    }

    // MARK: - Zero-Copy Fast Binary PLY -> [SplatPoint] Reader (SH0–SH3, Channel-Major f_rest)

    private struct BinaryPropertyLayout {
        let name: String
        let type: String
        let byteWidth: Int
        let offset: Int
    }

    /// Reads standard `binary_little_endian` 3DGS PLY directly into `[SplatPoint]` without per-vertex
    /// `PLYElement` enum allocations. Supports SH0, SH1 (9), SH2 (24), and SH3 (45) `f_rest` layouts
    /// (converting standard channel-major `f_rest` to RGB-interleaved `SplatPoint.Color`) and safely
    /// ignores trailing non-vertex elements such as SHARP's extrinsic/intrinsic metadata.
    private static func tryFastReadBinaryPLY(from url: URL) -> [SplatPoint]? {
        guard url.isFileURL,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }

        let headerTokenLF = Data("end_header\n".utf8)
        let headerTokenCRLF = Data("end_header\r\n".utf8)
        let headerRange: Range<Data.Index>
        if let r = data.range(of: headerTokenCRLF) {
            headerRange = r
        } else if let r = data.range(of: headerTokenLF) {
            headerRange = r
        } else {
            return nil
        }

        let headerEndOffset = headerRange.upperBound
        guard let headerString = String(data: data.subdata(in: 0..<headerEndOffset), encoding: .utf8) else {
            return nil
        }

        let lines = headerString.components(separatedBy: .newlines)
        guard let formatLine = lines.first(where: { $0.hasPrefix("format ") }),
              formatLine.contains("binary_little_endian") else {
            return nil
        }

        var vertexCount = 0
        var isParsingVertex = false
        var sawVertex = false
        var properties: [BinaryPropertyLayout] = []
        var currentOffset = 0

        for rawLine in lines {
            let tokens = rawLine.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if tokens.isEmpty { continue }

            if tokens[0] == "element" {
                if tokens.count >= 3 && tokens[1] == "vertex" {
                    // Require `vertex` to be the first element so payload starts immediately after header
                    if sawVertex { return nil }
                    vertexCount = Int(tokens[2]) ?? 0
                    isParsingVertex = true
                    sawVertex = true
                } else {
                    if !sawVertex {
                        // Another element precedes vertex -> let generic PLYReader handle offsets
                        return nil
                    }
                    isParsingVertex = false
                }
            } else if tokens[0] == "property" && isParsingVertex {
                guard tokens.count >= 3 else { return nil }
                let typeStr = tokens[1]
                let propName = tokens[2]
                let byteWidth: Int
                switch typeStr {
                case "float", "float32": byteWidth = 4
                case "double", "float64": byteWidth = 8
                case "uchar", "uint8": byteWidth = 1
                case "char", "int8": byteWidth = 1
                case "short", "int16": byteWidth = 2
                case "ushort", "uint16": byteWidth = 2
                case "int", "int32": byteWidth = 4
                case "uint", "uint32": byteWidth = 4
                default:
                    return nil
                }
                properties.append(BinaryPropertyLayout(name: propName, type: typeStr, byteWidth: byteWidth, offset: currentOffset))
                currentOffset += byteWidth
            }
        }

        guard vertexCount > 0, currentOffset > 0 else { return nil }
        let vertexStride = currentOffset
        let (payloadBytes, mulOv) = vertexCount.multipliedReportingOverflow(by: vertexStride)
        let (neededEnd, addOv) = headerEndOffset.addingReportingOverflow(payloadBytes)
        guard !mulOv, !addOv, data.count >= neededEnd else { return nil }

        func floatOffset(_ name: String) -> Int? {
            guard let p = properties.first(where: { $0.name == name }),
                  p.type == "float" || p.type == "float32" else {
                return nil
            }
            return p.offset
        }
        func uint8Offset(_ name: String) -> Int? {
            guard let p = properties.first(where: { $0.name == name }),
                  p.type == "uchar" || p.type == "uint8" else {
                return nil
            }
            return p.offset
        }

        guard let offX = floatOffset("x"),
              let offY = floatOffset("y"),
              let offZ = floatOffset("z"),
              let offS0 = floatOffset("scale_0"),
              let offS1 = floatOffset("scale_1"),
              let offS2 = floatOffset("scale_2"),
              let offR0 = floatOffset("rot_0"),
              let offR1 = floatOffset("rot_1"),
              let offR2 = floatOffset("rot_2"),
              let offR3 = floatOffset("rot_3"),
              let offOpacity = floatOffset("opacity") else {
            return nil
        }

        let offDC0 = floatOffset("f_dc_0")
        let offDC1 = floatOffset("f_dc_1")
        let offDC2 = floatOffset("f_dc_2")
        let hasSH0 = (offDC0 != nil && offDC1 != nil && offDC2 != nil)

        let offRed = uint8Offset("red")
        let offGreen = uint8Offset("green")
        let offBlue = uint8Offset("blue")
        let hasRGB8 = (offRed != nil && offGreen != nil && offBlue != nil)
        guard hasSH0 || hasRGB8 else { return nil }

        var fRestOffsets: [Int] = []
        if hasSH0 {
            var idx = 0
            while let off = floatOffset("f_rest_\(idx)") {
                fRestOffsets.append(off)
                idx += 1
            }
            // Accept standard SH0 (0), SH1 (9), SH2 (24), or SH3 (45); otherwise fallback
            if ![0, 9, 24, 45].contains(fRestOffsets.count) {
                return nil
            }
        }

        let perChannel = fRestOffsets.count / 3
        var points = [SplatPoint]()
        points.reserveCapacity(vertexCount)

        @inline(__always)
        func loadF32(_ base: UnsafeRawPointer, _ off: Int) -> Float {
            Float(bitPattern: base.advanced(by: off).loadUnaligned(as: UInt32.self).littleEndian)
        }

        data.withUnsafeBytes { raw in
            guard let basePtr = raw.baseAddress else { return }
            let verticesBase = basePtr.advanced(by: headerEndOffset)

            for i in 0..<vertexCount {
                let row = verticesBase.advanced(by: i * vertexStride)

                let pos = SIMD3<Float>(
                    loadF32(row, offX),
                    loadF32(row, offY),
                    loadF32(row, offZ)
                )

                let color: SplatPoint.Color
                if hasSH0 {
                    let sh0 = SIMD3<Float>(
                        loadF32(row, offDC0!),
                        loadF32(row, offDC1!),
                        loadF32(row, offDC2!)
                    )
                    if perChannel > 0 {
                        var coeffs = [SIMD3<Float>]()
                        coeffs.reserveCapacity(1 + perChannel)
                        coeffs.append(sh0)
                        for k in 0..<perChannel {
                            // Standard 3DGS PLY stores f_rest channel-major: R[0..n-1], G[0..n-1], B[0..n-1]
                            let r = loadF32(row, fRestOffsets[k])
                            let g = loadF32(row, fRestOffsets[k + perChannel])
                            let b = loadF32(row, fRestOffsets[k + 2 * perChannel])
                            coeffs.append(SIMD3<Float>(r, g, b))
                        }
                        color = .sphericalHarmonicFloat(coeffs)
                    } else {
                        color = .sphericalHarmonicFloat([sh0])
                    }
                } else {
                    let r = row.advanced(by: offRed!).load(as: UInt8.self)
                    let g = row.advanced(by: offGreen!).load(as: UInt8.self)
                    let b = row.advanced(by: offBlue!).load(as: UInt8.self)
                    color = .sRGBUInt8(SIMD3<UInt8>(r, g, b))
                }

                let logScale = SIMD3<Float>(
                    loadF32(row, offS0),
                    loadF32(row, offS1),
                    loadF32(row, offS2)
                )
                let opacityLogit = loadF32(row, offOpacity)
                let rw = loadF32(row, offR0)
                let rx = loadF32(row, offR1)
                let ry = loadF32(row, offR2)
                let rz = loadF32(row, offR3)

                points.append(SplatPoint(
                    position: pos,
                    color: color,
                    opacity: .logitFloat(opacityLogit),
                    scale: .exponent(logScale),
                    rotation: simd_quatf(ix: rx, iy: ry, iz: rz, r: rw)
                ))
            }
        }

        return points
    }
}
