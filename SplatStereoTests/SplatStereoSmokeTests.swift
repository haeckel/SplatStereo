import CoreGraphics
import Foundation
import ImageIO
import StereoStudioCore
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
}
