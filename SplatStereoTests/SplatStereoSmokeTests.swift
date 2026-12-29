import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import StereoStudioCore
import UniformTypeIdentifiers
import XCTest
@testable import SplatStereo

final class SplatStereoSmokeTests: XCTestCase {

    // MARK: - Helpers

    private func makeQuadrantColorImage(width: Int, height: Int) throws -> CGImage {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let rightHalf = x >= width / 2
                let bottomHalf = y >= height / 2
                switch (rightHalf, bottomHalf) {
                case (false, false): // 左上: 赤
                    rgba[i] = 220; rgba[i + 1] = 40; rgba[i + 2] = 30
                case (true, false):  // 右上: 緑
                    rgba[i] = 35; rgba[i + 1] = 200; rgba[i + 2] = 50
                case (false, true):  // 左下: 青
                    rgba[i] = 40; rgba[i + 1] = 80; rgba[i + 2] = 230
                case (true, true):   // 右下: クリーム
                    rgba[i] = 235; rgba[i + 1] = 215; rgba[i + 2] = 160
                }
                rgba[i + 3] = 255
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: bitmapInfo
        ))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func decodeRGB8(from url: URL) throws -> (rgba: [UInt8], width: Int, height: Int) {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = cg.width
        let h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: bitmapInfo
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (rgba, w, h)
    }

    private func parseLocalizationStringsFile(at url: URL) throws -> (keys: [String: String], duplicates: [String]) {
        let text = try String(contentsOf: url, encoding: .utf8)
        let pattern = #"^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;"#
        let regex = try NSRegularExpression(pattern: pattern)
        var map: [String: String] = [:]
        var duplicates: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let range = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
            guard let match = regex.firstMatch(in: rawLine, range: range),
                  let keyRange = Range(match.range(at: 1), in: rawLine),
                  let valRange = Range(match.range(at: 2), in: rawLine) else {
                continue
            }
            let key = String(rawLine[keyRange])
            let val = String(rawLine[valRange])
            if map[key] != nil {
                duplicates.append(key)
            } else {
                map[key] = val
            }
        }
        return (map, duplicates)
    }

    // MARK: - 1. 48-bpp 16-bit SBS RGB+D Handoff カラー分離テスト

    func testRGBD48BitHandoffSplitsLeftHalfColorPNGFaithfully() throws {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory
            .appendingPathComponent("SplatStereoSmokeTests-Handoff-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        let w = 32
        let h = 24
        let colorCG = try makeQuadrantColorImage(width: w, height: h)
        let depthValues: [Float] = (0..<(w * h)).map { Float($0) / Float(max(1, w * h - 1)) }

        let pkg = try StudioHandoffManager.writePackage(
            sourceApp: "ViewStereo",
            sourceTitle: "splat_handoff_scene",
            colorImage: colorCG,
            depthValues: depthValues,
            depthConvention: .disparityNearHigh,
            stagingRootURL: stagingRoot
        )
        let openURL = try XCTUnwrap(StudioHandoffManager.handoffURL(for: .splatstereo, id: pkg.id))
        let resolvedURL = try XCTUnwrap(StudioHandoffManager.resolveHandoffOpenURLIfApplicable(
            openURL,
            for: .splatstereo,
            stagingRootURL: stagingRoot
        ))
        XCTAssertTrue(RGBDImageCodec.isLikelyRGBDFilename(resolvedURL))

        // 48-bpp (16-bit RGB) SBS PNG として書き出されていることを確認
        let combinedSrc = try XCTUnwrap(CGImageSourceCreateWithURL(resolvedURL as CFURL, nil))
        let combinedCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(combinedSrc, 0, nil))
        XCTAssertEqual(combinedCG.width, w * 2)
        XCTAssertEqual(combinedCG.height, h)
        XCTAssertEqual(combinedCG.bitsPerComponent, 16)

        let split = try XCTUnwrap(RGBDImageCodec.prepareTemporaryRGBDImportIfApplicable(url: resolvedURL))
        defer { try? fm.removeItem(at: split.colorFileURL.deletingLastPathComponent()) }

        // `_rgbd` 接尾辞が除去された純粋カラー PNG が生成されること
        XCTAssertEqual(split.colorFileURL.lastPathComponent, "splat_handoff_scene.png")
        let decoded = try decodeRGB8(from: split.colorFileURL)
        XCTAssertEqual(decoded.width, w)
        XCTAssertEqual(decoded.height, h)

        let samples: [(x: Int, y: Int, expected: (Int, Int, Int))] = [
            (w / 4, h / 4, (220, 40, 30)),
            (w * 3 / 4, h / 4, (35, 200, 50)),
            (w / 4, h * 3 / 4, (40, 80, 230)),
            (w * 3 / 4, h * 3 / 4, (235, 215, 160)),
        ]
        for s in samples {
            let off = (s.y * decoded.width + s.x) * 4
            XCTAssertLessThanOrEqual(abs(Int(decoded.rgba[off]) - s.expected.0), 2)
            XCTAssertLessThanOrEqual(abs(Int(decoded.rgba[off + 1]) - s.expected.1), 2)
            XCTAssertLessThanOrEqual(abs(Int(decoded.rgba[off + 2]) - s.expected.2), 2)
        }
    }

    // MARK: - 2. ローカライズ文脈分離スモークテスト（生ファイル重複0 + バンドル両言語解決）

    func testLocalizationStringsSeparateCancelGenerationAndCancelButtons() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let enSourceURL = repoRoot.appendingPathComponent("SHARP/en.lproj/Localizable.strings")
        let jaSourceURL = repoRoot.appendingPathComponent("SHARP/ja.lproj/Localizable.strings")

        let enParsed = try parseLocalizationStringsFile(at: enSourceURL)
        let jaParsed = try parseLocalizationStringsFile(at: jaSourceURL)
        XCTAssertTrue(enParsed.duplicates.isEmpty, "en.lproj/Localizable.strings に重複キーがあります: \(enParsed.duplicates)")
        XCTAssertTrue(jaParsed.duplicates.isEmpty, "ja.lproj/Localizable.strings に重複キーがあります: \(jaParsed.duplicates)")
        XCTAssertEqual(Set(enParsed.keys.keys), Set(jaParsed.keys.keys), "EN/JA のキー集合が一致すべき")

        let enBundlePath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let jaBundlePath = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj"))
        let enBundle = try XCTUnwrap(Bundle(path: enBundlePath))
        let jaBundle = try XCTUnwrap(Bundle(path: jaBundlePath))

        let requiredKeys = [
            "cancel_generation_button",
            "cancel_button",
            "menu_load_project",
            "menu_save_project",
            "toolbar_zone_project",
            "menu_export_3dgs",
            "export_3dgs_panel_title",
            "export_3dgs_format_label",
            "export_3dgs_format_spz_v4",
            "export_3dgs_format_glb_spz_v4",
            "export_3dgs_format_glb_spz_v2",
            "export_3dgs_format_glb_uncompressed",
            "export_3dgs_in_progress",
            "export_3dgs_completed_fmt %@ %lld %@",
            "err_export_3dgs_failed %@",
            "err_export_3dgs_source_missing %@",
            "err_export_3dgs_unsupported_source %@",
            "err_export_3dgs_empty_scene",
            "err_gltf_requires_metal",
        ]
        var enVals: [String: String] = [:]
        var jaVals: [String: String] = [:]
        for key in requiredKeys {
            let enVal = enBundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
            let jaVal = jaBundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
            XCTAssertNotEqual(enVal, "__MISSING__", "EN バンドルでキー未解決: \(key)")
            XCTAssertNotEqual(jaVal, "__MISSING__", "JA バンドルでキー未解決: \(key)")
            XCTAssertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(jaVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNotEqual(enVal, key)
            XCTAssertNotEqual(jaVal, key)
            enVals[key] = enVal
            jaVals[key] = jaVal
        }

        XCTAssertNotEqual(
            enVals["cancel_generation_button"],
            enVals["cancel_button"],
            "EN で cancel_generation_button と cancel_button は異なる文脈の文字列として分離されるべき"
        )
        XCTAssertNotEqual(
            jaVals["cancel_generation_button"],
            jaVals["cancel_button"],
            "JA で cancel_generation_button と cancel_button は異なる文脈の文字列として分離されるべき"
        )
    }

    // MARK: - 3. SplatPLYSceneReader インメモリ PLY パース ＆ 不正ヘッダ検証

    func testSplatPLYSceneReaderParsesSyntheticPLYAndRejectsInvalidHeader() async throws {
        let validPLY = """
        ply
        format ascii 1.0
        element vertex 2
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header
        1.25 -0.5 2.0 0.5 0.0 -0.5 1.5 -2.0 -1.5 -1.0 1.0 0.0 0.0 0.0
        -0.75 0.25 3.5 0.0 0.5 0.25 0.0 -3.0 -2.5 -2.0 0.7071 0.7071 0.0 0.0
        """
        let validData = try XCTUnwrap(validPLY.data(using: .utf8))
        let reader = try SplatPLYSceneReader(validData)
        var points: [SplatPoint] = []
        for try await chunk in try await reader.read() {
            points.append(contentsOf: chunk)
        }

        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].position.x, 1.25, accuracy: 1e-5)
        XCTAssertEqual(points[0].position.y, -0.5, accuracy: 1e-5)
        XCTAssertEqual(points[0].position.z, 2.0, accuracy: 1e-5)
        XCTAssertEqual(points[0].scale.asExponent.x, -2.0, accuracy: 1e-5)
        XCTAssertEqual(points[0].opacity.asLogitFloat, 1.5, accuracy: 1e-5)
        XCTAssertEqual(points[1].position.x, -0.75, accuracy: 1e-5)
        XCTAssertEqual(points[1].position.z, 3.5, accuracy: 1e-5)

        // 不正ヘッダ（ply マジックなし）は例外で拒否されること
        let invalidData = try XCTUnwrap("not_a_ply_header\nend_header\n".data(using: .utf8))
        let badReader = try SplatPLYSceneReader(invalidData)
        do {
            let stream = try await badReader.read()
            for try await _ in stream {}
            XCTFail("不正な PLY ヘッダはエラーをスローすべき")
        } catch {
            // expected
        }
    }

    // MARK: - 4. ProjectData / ProjectSettings 後方互換デコード ＆ Codable 往復テスト

    func testProjectDataAndProjectSettingsBackwardCompatibleDecodingAndRoundTrip() throws {
        // 旧バージョン互換: 最小キー + レガシー Double 型の exportRepeats を含む JSON
        let legacyJSON = """
        {
          "bookmarks": [],
          "settings": {},
          "exportRepeats": 2.0
        }
        """
        let legacyData = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decodedLegacy = try JSONDecoder().decode(ProjectData.self, from: legacyData)

        XCTAssertNil(decodedLegacy.plyPath)
        XCTAssertTrue(decodedLegacy.bookmarks.isEmpty)
        XCTAssertEqual(decodedLegacy.settings.stereoMode, 4)
        XCTAssertEqual(decodedLegacy.settings.depth, 12.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.settings.fov, 35.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.settings.lightIntensity, 2.10, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.exportPreset, "bookmark")
        XCTAssertEqual(decodedLegacy.exportDuration, 5.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.exportRepeats, 2)
        XCTAssertTrue(decodedLegacy.isSmoothTransition)
        XCTAssertEqual(decodedLegacy.exportFrameDrop, 60)

        // フル項目 ProjectData の往復エンコード・デコード整合性
        let fullSettings = ProjectSettings(
            stereoMode: 0,
            focus: 0.15,
            depth: 18.5,
            roll: -1.25,
            bgMode: 1,
            backgroundColor: "#101010FF",
            backgroundColorBottom: "#202020FF",
            displayMode: 0,
            stereoBorderSize: 3.0,
            stereoBorderColor: "#000000FF",
            stereoSafetyLimitEnabled: true,
            dfwMode: 1,
            dfwAmount: 0.04,
            stereoPopOutRatio: 0.1,
            isCinemaRigMode: true,
            rigInteraxial: 65.0,
            rigConvergenceDistance: 2.5,
            rigFocalLength: 50.0,
            fov: 42.0,
            isSwapped: true,
            modelOffset: 0.2,
            modelOffsetX: -0.1,
            modelOffsetY: 0.05,
            modelScale: 1.25,
            lightingEnabled: true,
            lightAzimuth: 30.0,
            lightElevation: 60.0,
            lightIntensity: 1.8
        )
        let fullProject = ProjectData(
            plyPath: "/tmp/sample.ply",
            bookmarks: [],
            settings: fullSettings,
            exportPreset: "orbit",
            exportDuration: 8.0,
            exportRepeats: 3,
            isSmoothTransition: false,
            isPlayContinuously: false,
            isLoopSequence: false,
            exportFrameDrop: 30,
            useFrameDrop: true,
            sourceImageData: Data([0x89, 0x50, 0x4E, 0x47]),
            sourceImageFileName: "source.png"
        )
        let encoded = try JSONEncoder().encode(fullProject)
        let roundTripped = try JSONDecoder().decode(ProjectData.self, from: encoded)

        XCTAssertEqual(roundTripped.plyPath, "/tmp/sample.ply")
        XCTAssertEqual(roundTripped.exportPreset, "orbit")
        XCTAssertEqual(roundTripped.exportDuration, 8.0, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.exportRepeats, 3)
        XCTAssertEqual(roundTripped.useFrameDrop, true)
        XCTAssertEqual(roundTripped.sourceImageFileName, "source.png")
        XCTAssertEqual(roundTripped.sourceImageData, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(roundTripped.settings.isCinemaRigMode, true)
        XCTAssertEqual(roundTripped.settings.rigInteraxial ?? 0.0, 65.0, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.settings.dfwMode, 1)
        XCTAssertEqual(roundTripped.settings.stereoPopOutRatio ?? 0.0, 0.1, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.settings.isSwapped, true)
    }

    // MARK: - 5. .ssplat (ProjectData) .spz / .glb / .gltf 往復互換テスト

    func testProjectDataRoundTripWithSPZGLBandGLTFPaths() throws {
        let baseSettings = ProjectSettings(
            stereoMode: 4,
            focus: -24.0,
            depth: 12.0,
            roll: 0.0,
            bgMode: 0,
            backgroundColor: "#000000FF",
            backgroundColorBottom: "#333333FF",
            displayMode: 0,
            stereoBorderSize: 2.0,
            stereoBorderColor: "#000000FF",
            fov: 35.0,
            isSwapped: false,
            modelOffset: 0.0,
            modelOffsetX: 0.0,
            modelOffsetY: 0.0,
            modelScale: 1.0,
            lightingEnabled: false,
            lightAzimuth: 45.0,
            lightElevation: 50.0,
            lightIntensity: 2.10
        )

        let modelPaths = [
            "/tmp/archive/classic_scene.ply",
            "/tmp/archive/compressed_scene.spz",
            "/tmp/archive/gltf_binary_scene.glb",
            "/tmp/archive/gltf_json_scene.gltf",
        ]

        for path in modelPaths {
            let project = ProjectData(
                plyPath: path,
                bookmarks: [],
                settings: baseSettings,
                exportPreset: "bookmark",
                exportDuration: 5.0,
                exportRepeats: 1,
                isSmoothTransition: true,
                isPlayContinuously: true,
                isLoopSequence: true,
                exportFrameDrop: 60,
                useFrameDrop: false
            )
            let encoded = try JSONEncoder().encode(project)
            let jsonString = try XCTUnwrap(String(data: encoded, encoding: .utf8))
            XCTAssertTrue(jsonString.contains("\"plyPath\""), "既存 .ssplat JSON キー plyPath が維持されるべき")

            let decoded = try JSONDecoder().decode(ProjectData.self, from: encoded)
            XCTAssertEqual(decoded.plyPath, path)
        }
    }

    // MARK: - 6. 3DGS 書き出し形式オプション ＆ 一時 PLY → SPZ/GLB 変換・再読込スモークテスト

    private func makeBinarySHARPCompatiblePLY(vertexCount: Int, includeSH1: Bool) -> Data {
        var header = """
        ply
        format binary_little_endian 1.0
        element vertex \(vertexCount)
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        """
        if includeSH1 {
            for k in 0..<9 {
                header += "\nproperty float f_rest_\(k)"
            }
        }
        header += """

        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        element extrinsic 16
        property float extrinsic
        element version 3
        property uchar version
        end_header\n
        """

        var data = Data(header.utf8)
        func appendF32(_ v: Float) {
            var bits = v.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }

        for i in 0..<vertexCount {
            let t = Float(i) / Float(max(1, vertexCount - 1))
            appendF32((t - 0.5) * 2.0) // x
            appendF32(0.25 - t * 0.5)  // y
            appendF32(1.5 + t)         // z
            appendF32(0.4 - t * 0.6)   // f_dc_0
            appendF32(-0.2 + t * 0.4)  // f_dc_1
            appendF32(0.1)             // f_dc_2
            if includeSH1 {
                // Channel-major: R0, R1, R2, G0, G1, G2, B0, B1, B2
                let rVals: [Float] = [0.12, -0.08, 0.05]
                let gVals: [Float] = [-0.06, 0.14, -0.04]
                let bVals: [Float] = [0.03, 0.07, -0.11]
                for v in rVals + gVals + bVals { appendF32(v) }
            }
            appendF32(1.2)   // opacity logit
            appendF32(-3.5)  // scale_0
            appendF32(-3.8)  // scale_1
            appendF32(-4.1)  // scale_2
            // Unit quaternion (w, x, y, z)
            let q = simd_normalize(SIMD4<Float>(0.15, -0.25, 0.35, 0.88))
            appendF32(q.w)
            appendF32(q.x)
            appendF32(q.y)
            appendF32(q.z)
        }
        // Trailing SHARP-style non-vertex footer elements (must be safely ignored)
        for _ in 0..<16 { appendF32(1.0) }
        data.append(contentsOf: [UInt8(1), UInt8(0), UInt8(0)])
        return data
    }

    func testSplatExportFormatsAndTemporaryPLYConversionRoundTrip() async throws {
        // 1. UTType & Format definitions & Metal renderer requirement checks
        XCTAssertEqual(SplatExportFormat.allCases.count, 4)
        XCTAssertEqual(SplatExportFormat.spzV4.fileExtension, "spz")
        XCTAssertEqual(SplatExportFormat.glbSPZv4.fileExtension, "glb")
        XCTAssertEqual(SplatExportFormat.glbSPZv2.fileExtension, "glb")
        XCTAssertEqual(SplatExportFormat.glbUncompressed.fileExtension, "glb")

        XCTAssertEqual(UTType.glb.preferredFilenameExtension, "glb")
        XCTAssertTrue(UTType.glb.conforms(to: .data))
        XCTAssertEqual(UTType.gltf.preferredFilenameExtension, "gltf")
        XCTAssertTrue(UTType.gltf.conforms(to: .data))
        XCTAssertEqual(UTType.spz.preferredFilenameExtension, "spz")
        XCTAssertTrue(UTType.spz.conforms(to: .data))
        XCTAssertEqual(UTType.ply.preferredFilenameExtension, "ply")
        XCTAssertTrue(UTType.ply.conforms(to: .data))
        XCTAssertEqual(SplatExportFormat.spzV4.utType, .spz)
        XCTAssertEqual(SplatExportFormat.spzV4.utType.preferredFilenameExtension, "spz")
        XCTAssertEqual(SplatExportFormat.glbSPZv4.utType, .glb)
        XCTAssertEqual(SplatExportFormat.glbSPZv4.utType.preferredFilenameExtension, "glb")
        XCTAssertEqual(SplatExportFormat.glbSPZv2.utType.preferredFilenameExtension, "glb")
        XCTAssertEqual(SplatExportFormat.glbUncompressed.utType.preferredFilenameExtension, "glb")

        XCTAssertEqual(SplatExportFormat.spzV4.spzEncodeOptions?.version, 4)
        XCTAssertNil(SplatExportFormat.spzV4.gltfWriteOptions)
        XCTAssertEqual(SplatExportFormat.glbSPZv4.gltfWriteOptions?.compression, .spz(version: 4, flavor: .spz2))
        XCTAssertEqual(SplatExportFormat.glbSPZv2.gltfWriteOptions?.compression, .spz(version: 2, flavor: .spz2))
        XCTAssertEqual(SplatExportFormat.glbUncompressed.gltfWriteOptions?.compression, .uncompressed)

        XCTAssertTrue(SplatModelExporter.requiresMetalRenderer(for: URL(fileURLWithPath: "/tmp/a.glb")))
        XCTAssertTrue(SplatModelExporter.requiresMetalRenderer(for: URL(fileURLWithPath: "/tmp/a.GLTF")))
        XCTAssertFalse(SplatModelExporter.requiresMetalRenderer(for: URL(fileURLWithPath: "/tmp/a.ply")))
        XCTAssertFalse(SplatModelExporter.requiresMetalRenderer(for: URL(fileURLWithPath: "/tmp/a.spz")))
        XCTAssertTrue(SplatModelExporter.supportedDropExtensions.contains("glb"))
        XCTAssertTrue(SplatModelExporter.supportedDropExtensions.contains("gltf"))
        XCTAssertTrue(SplatModelExporter.supportedDropExtensions.contains("spz"))
        XCTAssertTrue(SplatModelExporter.supportedDropExtensions.contains("ssplat"))

        let sampleSrc = URL(fileURLWithPath: "/tmp/my_portrait.ply")
        XCTAssertEqual(SplatExportFormat.spzV4.defaultFileName(forSourceURL: sampleSrc), "my_portrait.spz")
        XCTAssertEqual(SplatExportFormat.glbSPZv4.defaultFileName(forSourceURL: sampleSrc), "my_portrait.glb")

        // 2. Temporary SHARP-compatible binary PLY (with trailing non-vertex elements + SH1) -> all 4 formats -> reload
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplatStereoExportSmoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let binarySH1PLYURL = tmpDir.appendingPathComponent("sharp_sh1.ply")
        try makeBinarySHARPCompatiblePLY(vertexCount: 32, includeSH1: true).write(to: binarySH1PLYURL)

        let baselinePoints = try await SplatModelExporter.loadPoints(from: binarySH1PLYURL)
        XCTAssertEqual(baselinePoints.count, 32)
        XCTAssertEqual(baselinePoints[0].color.shDegree, .sh1)
        // Verify channel-major f_rest was correctly interleaved to RGB
        let shCoeffs = baselinePoints[0].color.asSphericalHarmonicFloat
        XCTAssertEqual(shCoeffs[1].x, 0.12, accuracy: 1e-5)
        XCTAssertEqual(shCoeffs[1].y, -0.06, accuracy: 1e-5)
        XCTAssertEqual(shCoeffs[1].z, 0.03, accuracy: 1e-5)

        for format in SplatExportFormat.allCases {
            let outURL = tmpDir.appendingPathComponent("exported_\(format.rawValue).\(format.fileExtension)")
            let result = try await SplatModelExporter.export(from: binarySH1PLYURL, to: outURL, format: format)
            XCTAssertEqual(result.pointCount, 32)
            XCTAssertEqual(result.shDegree, 1)
            XCTAssertGreaterThan(result.outputByteCount, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))

            let reloaded = try await AutodetectSceneReader(outURL).readAll()
            XCTAssertEqual(reloaded.count, 32)
            let posTol: Float = (format == .glbUncompressed) ? 1e-5 : 1e-3
            XCTAssertLessThan(simd_distance(reloaded[0].position, baselinePoints[0].position), posTol)
            XCTAssertEqual(reloaded[0].color.shDegree, .sh1)

            if format == .spzV4 {
                let hdr = try SPZCodec.inspectHeader(from: Data(contentsOf: outURL))
                XCTAssertEqual(hdr.version, 4)
            } else {
                let meta = try GLTFGaussianSplatReader.inspectMetadata(Data(contentsOf: outURL))
                XCTAssertEqual(meta.pointCount, 32)
                XCTAssertEqual(meta.shDegree, 1)
                if format == .glbUncompressed {
                    XCTAssertNil(meta.spzCompressionExtension)
                } else {
                    XCTAssertEqual(meta.spzCompressionExtension, GLTFGaussianSplatConstants.spz2ExtensionName)
                }
            }
        }

        // 3. Error guards (.ksplat unsupported source & missing source file)
        let ksplatURL = tmpDir.appendingPathComponent("legacy.ksplat")
        try Data([0x01, 0x02, 0x03]).write(to: ksplatURL)
        do {
            _ = try await SplatModelExporter.export(
                from: ksplatURL,
                to: tmpDir.appendingPathComponent("out.spz"),
                format: .spzV4
            )
            XCTFail(".ksplat export should throw unsupportedSourceFormat")
        } catch let err as SplatModelExportError {
            XCTAssertEqual(err, .unsupportedSourceFormat(".ksplat"))
        }

        do {
            _ = try await SplatModelExporter.export(
                from: tmpDir.appendingPathComponent("does_not_exist.ply"),
                to: tmpDir.appendingPathComponent("out2.spz"),
                format: .spzV4
            )
            XCTFail("Missing source file should throw sourceFileMissing")
        } catch let err as SplatModelExportError {
            XCTAssertEqual(err, .sourceFileMissing("does_not_exist.ply"))
        }
    }

    // MARK: - 7. NSOpenPanel 拡張子ベース有効化判定（LaunchServices UTI 競合耐性）テスト

    func testOpenPanelShouldEnableFiltersModelsDirectoriesPackagesAndSymlinks() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory
            .appendingPathComponent("SplatStereoOpenPanelFilter-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        func touch(_ name: String) throws -> URL {
            let u = tmpDir.appendingPathComponent(name)
            try Data([0x00]).write(to: u)
            return u
        }

        // 1. All supported 3DGS extensions (lowercase & uppercase) -> enabled in .model & .all, disabled in .project
        let allowedModelNames = [
            "scene.ply", "scene.splat", "scene.spz", "scene.glb", "scene.gltf", "scene.ksplat",
            "UPPER.PLY", "UPPER.SPZ", "UPPER.GLB", "UPPER.GLTF"
        ]
        for name in allowedModelNames {
            let url = try touch(name)
            XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(url, mode: .model), "\(name) should be enabled for .model")
            XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(url, mode: .all), "\(name) should be enabled for .all")
            XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(url, mode: .project), "\(name) should be disabled for .project")
        }

        // 2. Non-model files (.ssplat, .mov, .png, .heic, .txt) -> disabled in .model
        let nonModelNames = ["proj.ssplat", "clip.mov", "photo.png", "spatial.heic", "readme.txt"]
        for name in nonModelNames {
            let url = try touch(name)
            XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(url, mode: .model), "\(name) should be disabled for .model")
        }

        // .ssplat and .json -> enabled in .project and .all
        let ssplatURL = tmpDir.appendingPathComponent("proj.ssplat")
        let jsonURL = try touch("legacy.JSON")
        XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(ssplatURL, mode: .project))
        XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(ssplatURL, mode: .all))
        XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(jsonURL, mode: .project))
        XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(jsonURL, mode: .model))

        // 3. Ordinary directory -> enabled (for folder traversal)
        let subDir = tmpDir.appendingPathComponent("SubFolder", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(subDir, mode: .model))
        XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(subDir, mode: .project))

        // 4. File packages (.app, .rtfd) -> disabled
        let appPkg = tmpDir.appendingPathComponent("FakeApp.app", isDirectory: true)
        try fm.createDirectory(at: appPkg.appendingPathComponent("Contents", isDirectory: true), withIntermediateDirectories: true)
        XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(appPkg, mode: .model), ".app package must be disabled")
        let rtfdPkg = tmpDir.appendingPathComponent("Doc.rtfd", isDirectory: true)
        try fm.createDirectory(at: rtfdPkg, withIntermediateDirectories: true)
        XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(rtfdPkg, mode: .model), ".rtfd package must be disabled")

        // 5. Valid symlink to .glb -> enabled; broken symlink -> safely disabled
        let validTarget = tmpDir.appendingPathComponent("scene.glb")
        let validLink = tmpDir.appendingPathComponent("alias_link")
        try fm.createSymbolicLink(at: validLink, withDestinationURL: validTarget)
        XCTAssertTrue(SplatModelExporter.shouldEnableOpenPanelURL(validLink, mode: .model))

        let brokenLink = tmpDir.appendingPathComponent("broken_link.glb")
        try fm.createSymbolicLink(at: brokenLink, withDestinationURL: tmpDir.appendingPathComponent("nonexistent.glb"))
        XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(brokenLink, mode: .model))

        // 6. Non-existent URL -> safely disabled
        XCTAssertFalse(SplatModelExporter.shouldEnableOpenPanelURL(tmpDir.appendingPathComponent("ghost.glb"), mode: .model))
    }

    // MARK: - 8. FastSplatPLYReader 高次 SH (f_rest) RGB インターリーブ ＆ SHARP SH0 128B フッター回帰テスト

    private func makeBinaryPLYForSHRegression(vertexCount: Int, shDegree: SHDegree, includeFullSHARPFooter: Bool) -> Data {
        let perChannel = shDegree.extraCoefficientCount
        let totalFRest = perChannel * 3

        var header = """
        ply
        format binary_little_endian 1.0
        element vertex \(vertexCount)
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        """
        if totalFRest > 0 {
            for idx in 0..<totalFRest {
                header += "\nproperty float f_rest_\(idx)"
            }
        }
        header += """

        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        """
        if includeFullSHARPFooter {
            header += """

            element extrinsic 16
            property float extrinsic
            element intrinsic 9
            property float intrinsic
            element image_size 2
            property uint image_size
            element frame 2
            property int frame
            element disparity 2
            property float disparity
            element color_space 1
            property uchar color_space
            element version 3
            property uchar version
            """
        }
        header += "\nend_header\n"

        var data = Data(header.utf8)
        func appendF32(_ v: Float) {
            var bits = v.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendI32(_ v: Int32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        for i in 0..<vertexCount {
            let fi = Float(i)
            appendF32(-1.0 + fi * 0.6)  // x
            appendF32(0.5 - fi * 0.25)  // y
            appendF32(2.0 + fi * 0.4)   // z
            appendF32(0.3 - fi * 0.1)   // f_dc_0
            appendF32(-0.2 + fi * 0.08) // f_dc_1
            appendF32(0.15 + fi * 0.05) // f_dc_2

            if perChannel > 0 {
                // Distinct non-overlapping ranges per channel and coefficient index (channel-major PLY order)
                for k in 0..<perChannel {
                    appendF32(0.10 + Float(k) * 0.02 + fi * 0.004)     // R[k] in [+0.10, +0.42]
                }
                for k in 0..<perChannel {
                    appendF32(-0.15 - Float(k) * 0.02 - fi * 0.004)    // G[k] in [-0.47, -0.15]
                }
                for k in 0..<perChannel {
                    appendF32(0.55 + Float(k) * 0.015 - fi * 0.003)    // B[k] in [+0.53, +0.78]
                }
            }

            appendF32(1.1 - fi * 0.2)   // opacity logit
            appendF32(-3.2 - fi * 0.1)  // scale_0
            appendF32(-3.6 - fi * 0.1)  // scale_1
            appendF32(-4.0 - fi * 0.1)  // scale_2

            let q = simd_normalize(SIMD4<Float>(0.1 + fi * 0.05, -0.2, 0.3, 0.9))
            appendF32(q.w)
            appendF32(q.x)
            appendF32(q.y)
            appendF32(q.z)
        }

        if includeFullSHARPFooter {
            // Exact 128-byte SHARP PLY footer:
            // extrinsic (16*4=64) + intrinsic (9*4=36) + image_size (2*4=8) + frame (2*4=8)
            // + disparity (2*4=8) + color_space (1) + version (3) = 128 bytes
            for _ in 0..<16 { appendF32(1.0) }
            for _ in 0..<9 { appendF32(512.0) }
            appendU32(1536); appendU32(1024)
            appendI32(0); appendI32(1)
            appendF32(0.1); appendF32(0.9)
            data.append(UInt8(1))
            data.append(contentsOf: [UInt8(1), UInt8(0), UInt8(0)])
        }
        return data
    }

    func testFastSplatPLYReaderInterleavesHigherOrderSHAndPreservesSH0SHARPFooter() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplatStereoFastPLYSH-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vertexCount = 4

        // 1. Higher-order SH1 (9), SH2 (24), and SH3 (45): verify RGB-interleaved Float16 layout
        for degree in [SHDegree.sh1, SHDegree.sh2, SHDegree.sh3] {
            let plyURL = tmpDir.appendingPathComponent("synthetic_sh\(degree.rawValue).ply")
            try makeBinaryPLYForSHRegression(
                vertexCount: vertexCount,
                shDegree: degree,
                includeFullSHARPFooter: false
            ).write(to: plyURL)

            let fastResult = try XCTUnwrap(try FastSplatPLYReader.tryFastLoad(from: plyURL, device: device))
            XCTAssertEqual(fastResult.chunk.splatCount, vertexCount)
            XCTAssertEqual(fastResult.chunk.shDegree, degree)
            let fastSH = try XCTUnwrap(fastResult.chunk.shCoefficients)

            let perChannel = degree.extraCoefficientCount
            let coeffsPerSplat = perChannel * 3
            XCTAssertEqual(fastSH.count, vertexCount * coeffsPerSplat)

            // Reference path via SplatModelExporter.loadPoints -> SplatChunk (supports SH1, SH2, SH3)
            let exporterPoints = try await SplatModelExporter.loadPoints(from: plyURL)
            let exporterChunk = try SplatChunk(device: device, from: exporterPoints)
            let exporterSH = try XCTUnwrap(exporterChunk.shCoefficients)
            XCTAssertEqual(exporterSH.count, fastSH.count)

            for idx in 0..<fastSH.count {
                XCTAssertEqual(
                    Float(fastSH.values[idx]),
                    Float(exporterSH.values[idx]),
                    accuracy: 1e-4,
                    "SH\(degree.rawValue) buffer mismatch vs SplatChunk at flat index \(idx)"
                )
            }

            // Direct per-vertex, per-coefficient, per-channel verification (guaranteed to fail on channel-major copy)
            for i in 0..<vertexCount {
                let fi = Float(i)
                let base = i * coeffsPerSplat
                for k in 0..<perChannel {
                    let expectedR = Float16(0.10 + Float(k) * 0.02 + fi * 0.004)
                    let expectedG = Float16(-0.15 - Float(k) * 0.02 - fi * 0.004)
                    let expectedB = Float16(0.55 + Float(k) * 0.015 - fi * 0.003)
                    XCTAssertEqual(fastSH.values[base + k * 3 + 0], expectedR, "SH\(degree.rawValue) R mismatch at v=\(i), k=\(k)")
                    XCTAssertEqual(fastSH.values[base + k * 3 + 1], expectedG, "SH\(degree.rawValue) G mismatch at v=\(i), k=\(k)")
                    XCTAssertEqual(fastSH.values[base + k * 3 + 2], expectedB, "SH\(degree.rawValue) B mismatch at v=\(i), k=\(k)")
                }
            }

            // For SH3 (45 f_rest), also cross-check directly against SplatPLYSceneReader -> SplatChunk
            if degree == .sh3 {
                let plyReaderPoints = try await SplatPLYSceneReader(plyURL).readAll()
                XCTAssertEqual(plyReaderPoints.count, vertexCount)
                let plyReaderChunk = try SplatChunk(device: device, from: plyReaderPoints)
                let plyReaderSH = try XCTUnwrap(plyReaderChunk.shCoefficients)
                XCTAssertEqual(plyReaderSH.count, fastSH.count)
                for idx in 0..<fastSH.count {
                    XCTAssertEqual(
                        Float(fastSH.values[idx]),
                        Float(plyReaderSH.values[idx]),
                        accuracy: 1e-4,
                        "SH3 buffer mismatch vs SplatPLYSceneReader at flat index \(idx)"
                    )
                }
                for i in 0..<vertexCount {
                    let a = fastResult.chunk.splats.values[i]
                    let b = plyReaderChunk.splats.values[i]
                    XCTAssertEqual(a.position.x, b.position.x, accuracy: 1e-5)
                    XCTAssertEqual(a.position.y, b.position.y, accuracy: 1e-5)
                    XCTAssertEqual(a.position.z, b.position.z, accuracy: 1e-5)
                    XCTAssertEqual(Float(a.colorSH0.r), Float(b.colorSH0.r), accuracy: 1e-3)
                    XCTAssertEqual(Float(a.colorSH0.a), Float(b.colorSH0.a), accuracy: 1e-3)
                }
            }
        }

        // 2. SH0 SHARP-format binary PLY (with exact 128-byte trailing metadata footer including uint image_size)
        let sharpSH0URL = tmpDir.appendingPathComponent("sharp_sh0_footer.ply")
        try makeBinaryPLYForSHRegression(
            vertexCount: vertexCount,
            shDegree: .sh0,
            includeFullSHARPFooter: true
        ).write(to: sharpSH0URL)

        let fastSH0 = try XCTUnwrap(try FastSplatPLYReader.tryFastLoad(from: sharpSH0URL, device: device))
        XCTAssertEqual(fastSH0.chunk.splatCount, vertexCount)
        XCTAssertEqual(fastSH0.chunk.shDegree, .sh0)
        XCTAssertNil(fastSH0.chunk.shCoefficients)

        let genericSH0 = try await SplatPLYSceneReader(sharpSH0URL).readAll()
        XCTAssertEqual(genericSH0.count, vertexCount)
        var expectedBBox = MetalBoundingBox()
        for i in 0..<vertexCount {
            expectedBBox.expand(by: genericSH0[i].position)
            let enc = fastSH0.chunk.splats.values[i]
            XCTAssertEqual(enc.position.x, genericSH0[i].position.x, accuracy: 1e-5)
            XCTAssertEqual(enc.position.y, genericSH0[i].position.y, accuracy: 1e-5)
            XCTAssertEqual(enc.position.z, genericSH0[i].position.z, accuracy: 1e-5)
            XCTAssertEqual(Float(enc.colorSH0.r), genericSH0[i].color.sh0.x, accuracy: 1e-3)
            XCTAssertEqual(Float(enc.colorSH0.a), genericSH0[i].opacity.asLinearFloat, accuracy: 1e-3)
        }
        XCTAssertEqual(fastSH0.boundingBox.minPoint.x, expectedBBox.minPoint.x, accuracy: 1e-5)
        XCTAssertEqual(fastSH0.boundingBox.maxPoint.z, expectedBBox.maxPoint.z, accuracy: 1e-5)
    }
}
