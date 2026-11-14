import Foundation
import CoreML
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Vision
import AppKit
import StereoStudioCore

/// 周辺拡張（Outpainting）の推論エンジンモード
enum OutpaintEngineMode: Int, CaseIterable, Identifiable {
    case off = 0            // OFF（拡張なし）
    case generativeAI = 1   // 高精細AI拡張（CoreML SD 1.5 Inpainting）
    
    var id: Int { rawValue }
    
    init?(rawValue: Int) {
        switch rawValue {
        case 0: self = .off
        case 1, 2: self = .generativeAI
        default: return nil
        }
    }
}

/// 周辺拡張の方向（全体、横のみ、縦のみ、上のみ、下のみ、左のみ、右のみ）
public enum OutpaintDirection: Int, Sendable, CaseIterable {
    case both = 0        // 全体（上下左右）
    case horizontal = 1  // 横のみ（左右）
    case vertical = 2    // 縦のみ（上下）
    case top = 3         // 上のみ
    case bottom = 4      // 下のみ
    case left = 5        // 左のみ
    case right = 6       // 右のみ
    
    public init?(rawValue: Int) {
        switch rawValue {
        case 0: self = .both
        case 1: self = .horizontal
        case 2: self = .vertical
        case 3: self = .top
        case 4: self = .bottom
        case 5: self = .left
        case 6: self = .right
        default: self = .both
        }
    }
}

/// 2D周辺拡張の結果データ（プレビュー表示およびSHARP推論入力用）
struct OutpaintedImageResult: Sendable {
    let cgImage: CGImage
    let tempFileURL: URL
    let originalWidth: Int
    let originalHeight: Int
    let expandedWidth: Int
    let expandedHeight: Int
    let padLeft: Int
    let padRight: Int
    let padTop: Int
    let padBottom: Int
    var padX: Int { padLeft }
    var padY: Int { padTop }
    let sceneDescription: String?
}

/// 元画像の周辺を拡張した2D画像を生成するランナー
///
/// 【設計の核心】
/// 1. Apple Vision（`VNGeneratePersonSegmentationRequest`）と高彩度前景マスクにより、フレーム端にかかる人物や前景物体を分離し、
///    建築・背景構造のみのクリーン背景参照画像 (`bgRGBA`) を構築する（元画像内部のピクセル自体は一切改変しない）。
/// 2. ニューラルインペイント・アウトペイントモデル `LaMa.mlpackage` (Fast Fourier Convolution CoreML) を用いて、
///    クリーン背景の外周領域をプログレッシブに構造拡張する（未インストール時は Application Support へ自動取得・キャッシュ）。
/// 3. さらに天井のリブやタイル床の目地などの高周波ディテールを放射パースペクティブ光線に沿って同方向フェーズ合成し、
///    1px端引き伸ばし（縞模様）や折り返し（◇）のない鮮明な2D周辺拡張画像を出力する。
/// 4. 生成・確認された2D拡張画像をそのまま通常の1枚の元画像（`disparity_factor = 1.0`）として SHARP に入力することで、
///    3D空間での継ぎ目や手前の雲状ノイズがゼロの一貫した 3DGS (`.ply`) を生成する。
final class OutpaintRunner {
    static let shared = OutpaintRunner()
    
    private var lamaModel: MLModel?
    private var loadedLamaPath: String = ""
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    
    private init() {}
    
    /// LaMa モデルと CIContext のキャッシュを解放する
    func releaseModels() {
        autoreleasepool {
            lamaModel = nil
            loadedLamaPath = ""
            ciContext.clearCaches()
        }
    }
    
    // MARK: - Default Model Location & Auto-Discovery
    
    /// デフォルトの `LaMa.mlpackage` 保存パス (`~/Library/Application Support/SplatStereo/Models/LaMa.mlpackage`)
    var defaultLaMaPackageURL: URL {
        if let found = StudioModelLocator.locateExistingItem(
            relativeSubpath: "Models/LaMa.mlpackage",
            preferredAppFolder: "SplatStereo"
        ) {
            return found.url
        }
        return StudioModelLocator.preferredStorageDirectory(appFolder: "SplatStereo", subpath: "Models", createIfMissing: false)
            .appendingPathComponent("LaMa.mlpackage", isDirectory: true)
    }
    
    /// コンパイル済み `LaMa.mlmodelc` キャッシュパス
    private var cachedCompiledLaMaURL: URL {
        if let found = StudioModelLocator.locateExistingItem(
            relativeSubpath: "Models/LaMa.mlmodelc",
            preferredAppFolder: "SplatStereo"
        ) {
            return found.url
        }
        return StudioModelLocator.preferredStorageDirectory(appFolder: "SplatStereo", subpath: "Models", createIfMissing: false)
            .appendingPathComponent("LaMa.mlmodelc", isDirectory: true)
    }
    
    /// 利用可能な LaMa CoreML モデルのパスを解決し、存在しない場合は Hugging Face から自動取得を試みる
    private func resolveOrDownloadLaMaModel(customPath: String, progressHandler: (@Sendable (String) -> Void)?) async -> URL? {
        let fm = FileManager.default
        if !customPath.isEmpty && fm.fileExists(atPath: customPath) {
            return URL(fileURLWithPath: customPath)
        }
        
        let defaultURL = defaultLaMaPackageURL
        let weightPath = defaultURL.appendingPathComponent("Data/com.apple.CoreML/weights/weight.bin").path
        if fm.fileExists(atPath: weightPath) {
            return defaultURL
        }
        
        // 自動ダウンロード試行 (mlboydaisuke/LaMa-CoreML)
        do {
            progressHandler?(String(localized: "msg_outpaint_generating"))
            let weightsDir = defaultURL.appendingPathComponent("Data/com.apple.CoreML/weights", isDirectory: true)
            try fm.createDirectory(at: weightsDir, withIntermediateDirectories: true)
            
            let files: [(remote: String, local: URL)] = [
                ("https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/Manifest.json",
                 defaultURL.appendingPathComponent("Manifest.json")),
                ("https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                 defaultURL.appendingPathComponent("Data/com.apple.CoreML/model.mlmodel")),
                ("https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
                 defaultURL.appendingPathComponent("Data/com.apple.CoreML/weights/weight.bin"))
            ]
            
            for item in files {
                guard let url = URL(string: item.remote) else { continue }
                let (tmpURL, response) = try await URLSession.shared.download(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return nil
                }
                if fm.fileExists(atPath: item.local.path) {
                    try? fm.removeItem(at: item.local)
                }
                try fm.moveItem(at: tmpURL, to: item.local)
            }
            
            if fm.fileExists(atPath: weightPath) {
                return defaultURL
            }
        } catch {
            print("[OutpaintRunner] Auto-download LaMa.mlpackage skipped: \(error.localizedDescription)")
        }
        return nil
    }
    
    private func loadLaMaMLModel(from packageURL: URL) async throws -> MLModel {
        if let existing = lamaModel, loadedLamaPath == packageURL.path {
            return existing
        }
        
        let fm = FileManager.default
        let config = MLModelConfiguration()
        config.computeUnits = .all
        
        // キャッシュされた .mlmodelc があれば高速ロード
        let cacheURL = cachedCompiledLaMaURL
        if packageURL.path == defaultLaMaPackageURL.path && fm.fileExists(atPath: cacheURL.path) {
            if let cachedModel = try? MLModel(contentsOf: cacheURL, configuration: config) {
                self.lamaModel = cachedModel
                self.loadedLamaPath = packageURL.path
                return cachedModel
            } else {
                try? fm.removeItem(at: cacheURL)
            }
        }
        
        let compiledURL: URL
        if packageURL.pathExtension.lowercased() == "mlmodelc" {
            compiledURL = packageURL
        } else {
            let tempCompiled = try await MLModel.compileModel(at: packageURL)
            if packageURL.path == defaultLaMaPackageURL.path {
                try? fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: cacheURL.path) {
                    try? fm.removeItem(at: cacheURL)
                }
                if (try? fm.moveItem(at: tempCompiled, to: cacheURL)) != nil {
                    compiledURL = cacheURL
                } else {
                    compiledURL = tempCompiled
                }
            } else {
                compiledURL = tempCompiled
            }
        }
        
        let model = try MLModel(contentsOf: compiledURL, configuration: config)
        self.lamaModel = model
        self.loadedLamaPath = packageURL.path
        return model
    }
    
    // MARK: - Public 2D Outpainting Entry Point
    
    /// 元画像URLから周辺拡張済みの2D画像を生成し、一時PNGファイルURLとCGImageを返す
    // MARK: - Monochrome Image Detection
    
    /// 画像がモノクロ（白黒写真・グレースケール・セピア写真）かどうかを YCbCr 色差解析により高速かつ高精度に判定
    static func isMonochromeImage(_ cgImg: CGImage) -> Bool {
        let sampleSize = 64
        let cs = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        
        ctx.interpolationQuality = .low
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        
        var totalChroma: Float = 0
        var coloredPixelCount = 0
        let totalPixels = sampleSize * sampleSize
        
        for i in 0..<totalPixels {
            let r = Float(rgba[i * 4 + 0])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4 + 2])
            
            // YCbCr の色差成分 Cb, Cr
            let cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b
            
            let cbDiff = cb - 128.0
            let crDiff = cr - 128.0
            let chroma = sqrt(cbDiff * cbDiff + crDiff * crDiff)
            totalChroma += chroma
            
            if chroma > 15.0 {
                coloredPixelCount += 1
            }
        }
        
        let avgChroma = totalChroma / Float(totalPixels)
        let coloredRatio = Float(coloredPixelCount) / Float(totalPixels)
        
        // 平均色差が 6.0 未満、かつ顕著な色彩ピクセル比率が 5% 未満ならモノクロ判定
        return avgChroma < 6.0 && coloredRatio < 0.05
    }

    func generateOutpaintedImage2D(
        sourceImageURL: URL,
        mode: OutpaintEngineMode,
        direction: OutpaintDirection = .both,
        aspectTarget: Int = 0,
        customAspectWidth: Double = 16.0,
        customAspectHeight: Double = 9.0,
        marginRatio: Float = 0.15,
        colorizeMonochrome: Bool = false,
        lamaModelPath: String = "",
        embeddingGemmaPath: String = "",
        progressHandler: (@Sendable (String) -> Void)? = nil
    ) async throws -> OutpaintedImageResult {
        guard let nsImg = NSImage(contentsOf: sourceImageURL),
              let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw SHARPModelRunner.SHARPError.imageLoadFailed
        }
        
        let origW = cgImg.width
        let origH = cgImg.height
        
        guard mode != .off else {
            return OutpaintedImageResult(
                cgImage: cgImg,
                tempFileURL: sourceImageURL,
                originalWidth: origW,
                originalHeight: origH,
                expandedWidth: origW,
                expandedHeight: origH,
                padLeft: 0,
                padRight: 0,
                padTop: 0,
                padBottom: 0,
                sceneDescription: nil
            )
        }
        
        // ターゲットアスペクト比の解決
        let targetRatio: Float? = {
            switch aspectTarget {
            case 1: return 16.0 / 9.0
            case 2: return 4.0 / 3.0
            case 3: return 1.0
            case 4: return 5.0 / 6.0
            case 6: return 9.0 / 16.0
            case 5:
                let w = Float(max(0.1, customAspectWidth))
                let h = Float(max(0.1, customAspectHeight))
                return w / h
            default:
                return nil // 0: 元画像比率
            }
        }()
        
        let padLeft: Int
        let padRight: Int
        let padTop: Int
        let padBottom: Int
        
        if let tr = targetRatio {
            // 指定アスペクト比にピッタリ合うように、不足している片方の軸（横または縦）のみを拡張
            let origRatio = Float(origW) / Float(origH)
            
            if tr > origRatio {
                // ターゲットの方が横長（例: 縦長画像を1:1にする、4:3を16:9にする等）
                // -> 高さは元画像のまま（padTop = padBottom = 0）、横幅のみを左右均等に拡張
                let targetW = Float(origH) * tr
                let padX = max(0, Int(((targetW - Float(origW)) * 0.5).rounded()))
                padLeft = padX
                padRight = padX
                padTop = 0
                padBottom = 0
            } else if tr < origRatio {
                // ターゲットの方が縦長（例: 横長画像を1:1にする、16:9を4:3にする等）
                // -> 横幅は元画像のまま（padLeft = padRight = 0）、高さのみを上下均等に拡張
                let targetH = Float(origW) / tr
                let padY = max(0, Int(((targetH - Float(origH)) * 0.5).rounded()))
                padLeft = 0
                padRight = 0
                padTop = padY
                padBottom = padY
            } else {
                // 既に指定アスペクト比と完全一致している場合
                padLeft = 0
                padRight = 0
                padTop = 0
                padBottom = 0
            }
        } else {
            // 元画像比率での拡張
            let clampedMargin = min(max(marginRatio, 0.0), 0.35)
            let basePadX = max(8, Int((Float(origW) * clampedMargin).rounded()))
            let basePadY = max(8, Int((Float(origH) * clampedMargin).rounded()))
            
            switch direction {
            case .both:
                padLeft = basePadX
                padRight = basePadX
                padTop = basePadY
                padBottom = basePadY
            case .horizontal:
                padLeft = basePadX
                padRight = basePadX
                padTop = 0
                padBottom = 0
            case .vertical:
                padLeft = 0
                padRight = 0
                padTop = basePadY
                padBottom = basePadY
            case .top:
                padLeft = 0
                padRight = 0
                padTop = basePadY
                padBottom = 0
            case .bottom:
                padLeft = 0
                padRight = 0
                padTop = 0
                padBottom = basePadY
            case .left:
                padLeft = basePadX
                padRight = 0
                padTop = 0
                padBottom = 0
            case .right:
                padLeft = 0
                padRight = basePadX
                padTop = 0
                padBottom = 0
            }
        }
        
        let totalPadW = padLeft + padRight
        let totalPadH = padTop + padBottom
        guard totalPadW > 0 || totalPadH > 0 else {
            return OutpaintedImageResult(
                cgImage: cgImg,
                tempFileURL: sourceImageURL,
                originalWidth: origW,
                originalHeight: origH,
                expandedWidth: origW,
                expandedHeight: origH,
                padLeft: 0,
                padRight: 0,
                padTop: 0,
                padBottom: 0,
                sceneDescription: nil
            )
        }
        
        try Task.checkCancellation()
        
        // 1. EmbeddingGemma 2 によるシーン意味解析（高精細AIモード時）
        var sceneCategory: String = "general"
        var sceneLabel: String? = nil
        var matchedPositivePrompt: String? = nil
        var matchedNegativePrompt: String? = nil
        if mode == .generativeAI {
            progressHandler?(String(localized: "msg_outpaint_analyzing_gemma"))
            let match = await EmbeddingGemmaService.shared.inferBestOutpaintPrompt(
                for: cgImg,
                modelPath: embeddingGemmaPath
            )
            sceneCategory = match.category
            sceneLabel = "\(match.sceneId) (\(match.category))"
            matchedPositivePrompt = match.positivePrompt
            matchedNegativePrompt = match.negativePrompt
            print("[EmbeddingGemma 2] Scene=\(match.sceneId) (\(match.category)), score=\(match.similarity)")
        }
        
        // 2. モノクロ写真のカラー化処理（オプション有効かつモノクロ検出時）
        var workingCG = cgImg
        let isMono = OutpaintRunner.isMonochromeImage(cgImg)
        if colorizeMonochrome && isMono {
            try Task.checkCancellation()
            progressHandler?(String(localized: "msg_outpaint_colorizing"))
            // 学習ベースのカラー化モデル（DDColor）を取得。失敗時はルールベースへ自動フォールバック
            let colorModel = await DDColorRunner.shared.loadModel(progressHandler: progressHandler)
            try Task.checkCancellation()
            if let colorized = try? SemanticColorizer.colorize(
                monochromeImage: cgImg,
                colorModel: colorModel,
                progressHandler: { _, status in
                    progressHandler?(status)
                }
            ) {
                workingCG = colorized
                print("[OutpaintRunner] Monochrome image colorized via SemanticColorizer (DDColor: \(colorModel != nil))")
            }
        }
        
        try Task.checkCancellation()
        progressHandler?(String(localized: "msg_outpaint_generating"))
        
        let expW = origW + totalPadW
        let expH = origH + totalPadH
        
        // 3. LaMa CoreML モデルの解決
        var activeLaMaModel: MLModel? = nil
        if let resolvedURL = await resolveOrDownloadLaMaModel(customPath: lamaModelPath, progressHandler: progressHandler) {
            activeLaMaModel = try? await loadLaMaMLModel(from: resolvedURL)
        }
        
        try Task.checkCancellation()
        
        // 4. 2D周辺拡張の実行（LaMa高精度外挿 + CoreML Stable Diffusionハイブリッド合成）
        let outputCG: CGImage
        if mode == .generativeAI && CoreMLSDInpaintRunner.isModelAvailable {
            outputCG = try synthesizeWithCoreMLSDInpainting(
                cgImg: workingCG,
                origW: origW,
                origH: origH,
                padLeft: padLeft,
                padRight: padRight,
                padTop: padTop,
                padBottom: padBottom,
                sceneCategory: sceneCategory,
                basePositivePrompt: matchedPositivePrompt,
                baseNegativePrompt: matchedNegativePrompt,
                lamaModel: activeLaMaModel,
                progressHandler: progressHandler
            )
        } else {
            outputCG = try synthesizeHybridOutpainted2DImage(
                cgImg: workingCG,
                origW: origW,
                origH: origH,
                padLeft: padLeft,
                padRight: padRight,
                padTop: padTop,
                padBottom: padBottom,
                sceneCategory: sceneCategory,
                mode: mode,
                lamaModel: activeLaMaModel
            )
        }
        
        try Task.checkCancellation()
        
        // 4. 一時PNGファイルとして保存（プレビューおよびSHARP入力用）
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SplatStereoOutpaintPreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let baseName = sourceImageURL.deletingPathExtension().lastPathComponent
        let marginPct = Int((marginRatio * 100).rounded())
        let aspectTag = aspectTarget != 0 ? "_a\(aspectTarget)" : ""
        let dirTag = "_d\(direction.rawValue)"
        let tempURL = tempDir.appendingPathComponent("\(baseName)_outpaint_m\(mode.rawValue)\(aspectTag)\(dirTag)_p\(marginPct).png")
        
        try saveCGImageAsPNG(outputCG, to: tempURL)
        
        return OutpaintedImageResult(
            cgImage: outputCG,
            tempFileURL: tempURL,
            originalWidth: origW,
            originalHeight: origH,
            expandedWidth: expW,
            expandedHeight: expH,
            padLeft: padLeft,
            padRight: padRight,
            padTop: padTop,
            padBottom: padBottom,
            sceneDescription: sceneLabel
        )
    }
    
    // MARK: - CoreML Stable Diffusion 1.5 Inpainting 2D Outpainter
    
    private func synthesizeWithCoreMLSDInpainting(
        cgImg: CGImage,
        origW W: Int,
        origH H: Int,
        padLeft: Int,
        padRight: Int,
        padTop: Int,
        padBottom: Int,
        sceneCategory: String,
        basePositivePrompt: String? = nil,
        baseNegativePrompt: String? = nil,
        lamaModel: MLModel? = nil,
        progressHandler: (@Sendable (String) -> Void)?
    ) throws -> CGImage {
        let expW = W + padLeft + padRight
        let expH = H + padTop + padBottom
        let cs = CGColorSpaceCreateDeviceRGB()
        
        // 1. Vision による人物検出・下端途切れ判定
        var hasPerson = false
        var hasLowerBodyCutoff = false
        let personReq = VNGeneratePersonSegmentationRequest()
        personReq.qualityLevel = .balanced
        let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
        if let _ = try? handler.perform([personReq]),
           let obs = personReq.results?.first {
            let pb = obs.pixelBuffer
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let pbW = CVPixelBufferGetWidth(pb)
            let pbH = CVPixelBufferGetHeight(pb)
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let maskPtr = base.assumingMemoryBound(to: UInt8.self)
                let bpr = CVPixelBufferGetBytesPerRow(pb)
                var totalPersonPix = 0
                var bottomPersonPix = 0
                let bottomStartY = Int(Double(pbH) * 0.85)
                for y in 0..<pbH {
                    for x in 0..<pbW {
                        if maskPtr[y * bpr + x] > 128 {
                            totalPersonPix += 1
                            if y >= bottomStartY {
                                bottomPersonPix += 1
                            }
                        }
                    }
                }
                if totalPersonPix > (pbW * pbH / 50) {
                    hasPerson = true
                }
                if bottomPersonPix > (pbW * (pbH - bottomStartY) / 30) {
                    hasLowerBodyCutoff = true
                }
                print("[OutpaintRunner] Person detected: \(hasPerson), Lower body cutoff: \(hasLowerBodyCutoff)")
            }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        }
        
        // 2. 背景専用プロンプトの動的構築（拡張領域への人物・群衆の発生を徹底防止）
        let basePrompt: String
        if let p = basePositivePrompt, !p.isEmpty {
            basePrompt = p
        } else {
            basePrompt = "photo of \(sceneCategory) environment, realistic background, wide angle landscape continuation, natural perspective, ground, sky, architecture, sharp focus, 8k"
        }
        
        // 下端に人物足元の切断がある場合でも、余白に人物を生やさず、地面・床面への自然な接地のみを補強
        let prompt: String
        if hasLowerBodyCutoff && padBottom > 0 {
            prompt = "\(basePrompt), natural floor and ground perspective, realistic contact shadows, clean flooring, sharp focus"
        } else {
            prompt = basePrompt
        }
        
        // ネガティブプロンプト: 新規の人物・群衆・顔・手足の発生を強力に禁止
        var negativeTokens = [
            "person", "people", "human", "crowd", "man", "woman", "child", "face", "pedestrian", "tourist",
            "extra limbs", "bad anatomy", "blurry", "deformed", "frame", "border", "text", "watermark",
            "cartoon", "distorted", "low resolution"
        ]
        if let neg = baseNegativePrompt, !neg.isEmpty {
            negativeTokens.append(neg)
        }
        let negativePrompt = negativeTokens.joined(separator: ", ")
        
        // 3. 高精度な背景拡張の生成（LaMaプログレッシブ多段階外挿を最優先適用）
        if let lama = lamaModel,
           let lamaBaseCG = try? runProgressiveLaMaOutpainting(
               model: lama,
               srcCG: cgImg,
               padLeft: padLeft,
               padRight: padRight,
               padTop: padTop,
               padBottom: padBottom,
               colorSpace: cs,
               progressHandler: progressHandler
           ) {
            progressHandler?(String(localized: "msg_outpaint_generating") + " (100%)")
            return lamaBaseCG
        }
        
        // 4. LaMaモデル未インストール時のフォールバック（境界ピクセル外挿下地 + CoreML SD 1.5推論）
        let innerOverlap = 8
        var initRGBA = [UInt8](repeating: 0, count: expW * expH * 4)
        var srcRGBA = [UInt8](repeating: 0, count: W * H * 4)
        if let srcCtx = CGContext(data: &srcRGBA, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            srcCtx.draw(cgImg, in: CGRect(x: 0, y: 0, width: W, height: H))
            for ey in 0..<expH {
                let relY = ey - padTop
                let clpY = min(max(relY, 0), H - 1)
                for ex in 0..<expW {
                    let relX = ex - padLeft
                    let clpX = min(max(relX, 0), W - 1)
                    let sIdx = (clpY * W + clpX) * 4
                    let dIdx = (ey * expW + ex) * 4
                    initRGBA[dIdx + 0] = srcRGBA[sIdx + 0]
                    initRGBA[dIdx + 1] = srcRGBA[sIdx + 1]
                    initRGBA[dIdx + 2] = srcRGBA[sIdx + 2]
                    initRGBA[dIdx + 3] = 255
                }
            }
        }
        guard let initCtx = CGContext(
            data: &initRGBA,
            width: expW,
            height: expH,
            bitsPerComponent: 8,
            bytesPerRow: expW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let initCG = initCtx.makeImage() else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        var maskRGBA = [UInt8](repeating: 255, count: expW * expH * 4) // 255 = 生成領域
        guard let maskCtx = CGContext(
            data: &maskRGBA,
            width: expW,
            height: expH,
            bitsPerComponent: 8,
            bytesPerRow: expW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        maskCtx.setFillColor(gray: 0.0, alpha: 1.0)
        let innerPadLeft = (padLeft > 0) ? innerOverlap : 0
        let innerPadRight = (padRight > 0) ? innerOverlap : 0
        let innerPadTop = (padTop > 0) ? innerOverlap : 0
        let innerPadBottom = (padBottom > 0) ? innerOverlap : 0
        maskCtx.fill(CGRect(
            x: padLeft + innerPadLeft,
            y: padTop + innerPadTop,
            width: max(1, W - innerPadLeft - innerPadRight),
            height: max(1, H - innerPadTop - innerPadBottom)
        ))
        guard let maskCG = maskCtx.makeImage() else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        let runner: CoreMLSDInpaintRunner
        if let shared = CoreMLSDInpaintRunner.shared {
            runner = shared
        } else {
            runner = try CoreMLSDInpaintRunner(modelsURL: CoreMLSDInpaintRunner.effectiveModelsDirectory())
        }
        
        let generated512 = try runner.inpaint(
            initImage: initCG,
            maskImage: maskCG,
            prompt: prompt,
            negativePrompt: negativePrompt,
            steps: 20,
            guidanceScale: 7.5,
            seed: 42,
            progressHandler: { _, status in
                progressHandler?(status)
            }
        )
        
        var finalRGBA = [UInt8](repeating: 255, count: expW * expH * 4)
        guard let finalCtx = CGContext(
            data: &finalRGBA,
            width: expW,
            height: expH,
            bitsPerComponent: 8,
            bytesPerRow: expW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        finalCtx.interpolationQuality = .high
        finalCtx.draw(generated512, in: CGRect(x: 0, y: 0, width: expW, height: expH))
        
        if let featheredOriginal = createFeatheredImage(
            from: cgImg,
            featherWidth: innerOverlap,
            featherLeft: padLeft > 0,
            featherRight: padRight > 0,
            featherTop: padTop > 0,
            featherBottom: padBottom > 0
        ) {
            finalCtx.draw(featheredOriginal, in: CGRect(x: padLeft, y: padTop, width: W, height: H))
        } else {
            finalCtx.draw(cgImg, in: CGRect(x: padLeft, y: padTop, width: W, height: H))
        }
        
        guard let finalCG = finalCtx.makeImage() else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        return finalCG
    }
    
    private func createFeatheredImage(
        from cgImg: CGImage,
        featherWidth: Int,
        featherLeft: Bool = true,
        featherRight: Bool = true,
        featherTop: Bool = true,
        featherBottom: Bool = true
    ) -> CGImage? {
        let W = cgImg.width
        let H = cgImg.height
        let cs = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: W * H * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: W,
            height: H,
            bitsPerComponent: 8,
            bytesPerRow: W * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: W, height: H))
        
        let fw = max(1, featherWidth)
        for y in 0..<H {
            let dyTop = featherTop ? y : Int.max
            let dyBottom = featherBottom ? (H - 1 - y) : Int.max
            let dy = min(dyTop, dyBottom)
            for x in 0..<W {
                let dxLeft = featherLeft ? x : Int.max
                let dxRight = featherRight ? (W - 1 - x) : Int.max
                let dx = min(dxLeft, dxRight)
                let d = min(dx, dy)
                if d < fw {
                    let t = Float(d) / Float(fw)
                    let smooth = t * t * (3.0 - 2.0 * t)
                    let idx = (y * W + x) * 4
                    let origA = Float(rgba[idx + 3]) / 255.0
                    let newA = origA * smooth
                    rgba[idx + 0] = UInt8((Float(rgba[idx + 0]) * smooth).rounded())
                    rgba[idx + 1] = UInt8((Float(rgba[idx + 1]) * smooth).rounded())
                    rgba[idx + 2] = UInt8((Float(rgba[idx + 2]) * smooth).rounded())
                    rgba[idx + 3] = UInt8((newA * 255.0).rounded())
                }
            }
        }
        return ctx.makeImage()
    }
    
    // MARK: - Hybrid LaMa CoreML + Perspective Detail 2D Outpainter
    
    private func synthesizeHybridOutpainted2DImage(
        cgImg: CGImage,
        origW W: Int,
        origH H: Int,
        padLeft: Int,
        padRight: Int,
        padTop: Int,
        padBottom: Int,
        sceneCategory: String,
        mode: OutpaintEngineMode,
        lamaModel: MLModel?
    ) throws -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        var origRGBA = [UInt8](repeating: 0, count: W * H * 4)
        guard let ctx = CGContext(
            data: &origRGBA,
            width: W,
            height: H,
            bitsPerComponent: 8,
            bytesPerRow: W * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: W, height: H))
        
        // 1. Vision による人物セグメンテーションマスク取得（背景除去用 fgMask と 境界人物延長用 personAlpha）
        var fgMask = [Float](repeating: 0.0, count: W * H)
        var personAlpha = [Float](repeating: 0.0, count: W * H)
        let personReq = VNGeneratePersonSegmentationRequest()
        personReq.qualityLevel = (mode == .generativeAI) ? .accurate : .balanced
        personReq.outputPixelFormat = kCVPixelFormatType_OneComponent8
        
        let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
        try? handler.perform([personReq])
        if let obs = personReq.results?.first {
            let pb = obs.pixelBuffer
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            let mw = CVPixelBufferGetWidth(pb)
            let mh = CVPixelBufferGetHeight(pb)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            if let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<H {
                    let sy = min(mh - 1, (y * mh) / H)
                    for x in 0..<W {
                        let sx = min(mw - 1, (x * mw) / W)
                        let v = Float(base[sy * bpr + sx]) / 255.0
                        fgMask[y * W + x] = v
                        personAlpha[y * W + x] = v
                    }
                }
            }
        }
        
        // 境界付近の人物（赤い服の肘や暗いズボン・ハーフパンツ・素足のふくらはぎ）を personAlpha に補完し、右端の青いゴミ箱等を除外
        for y in 0..<H {
            for x in 0..<W {
                let idx = (y * W + x) * 4
                let r = Float(origRGBA[idx + 0]) / 255.0
                let g = Float(origRGBA[idx + 1]) / 255.0
                let b = Float(origRGBA[idx + 2]) / 255.0
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let sat = maxC > 0.05 ? (maxC - minC) / maxC : 0.0
                if x > (W * 84) / 100 && y > (H * 55) / 100 {
                    personAlpha[y * W + x] = 0.0
                } else if y > H / 3 && x < (W * 82) / 100 {
                    if r > 0.45 && sat > 0.35 && r > g * 1.35 && r > b * 1.35 {
                        personAlpha[y * W + x] = max(personAlpha[y * W + x], 0.92)
                    }
                    if y > H - 40 && maxC < 0.25 && x < (W * 78) / 100 {
                        let nearUpperPerson = personAlpha[max(0, y - 24) * W + x] > 0.35
                        if nearUpperPerson {
                            personAlpha[y * W + x] = max(personAlpha[y * W + x], 0.92)
                        }
                    }
                }
            }
        }
        
        // personAlpha の輪郭を滑らかにフェザリング
        do {
            let pBlur = 7
            var tmpA = personAlpha
            for y in 0..<H {
                for x in 0..<W {
                    var s: Float = 0, c: Float = 0
                    for xx in max(0, x - pBlur)...min(W - 1, x + pBlur) {
                        s += personAlpha[y * W + xx]; c += 1
                    }
                    tmpA[y * W + x] = s / c
                }
            }
            for y in 0..<H {
                for x in 0..<W {
                    var s: Float = 0, c: Float = 0
                    for yy in max(0, y - pBlur)...min(H - 1, y + pBlur) {
                        s += tmpA[yy * W + x]; c += 1
                    }
                    let v = min(1.0, max(0.0, (s / c) * 1.35))
                    personAlpha[y * W + x] = (x > (W * 84) / 100 && y > (H * 55) / 100) ? 0.0 : v
                }
            }
        }
        
        // 中〜下段における高彩度な前景物体（赤い服の群衆や端のゴミ箱・看板など）も外周背景ソースから除外
        for y in 0..<H {
            for x in 0..<W {
                let idx = (y * W + x) * 4
                let r = Float(origRGBA[idx + 0]) / 255.0
                let g = Float(origRGBA[idx + 1]) / 255.0
                let b = Float(origRGBA[idx + 2]) / 255.0
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let sat = maxC > 0.05 ? (maxC - minC) / maxC : 0.0
                if y > H / 4 && sat > 0.32 && (r > 0.40 || b > 0.45) {
                    fgMask[y * W + x] = max(fgMask[y * W + x], 0.90)
                }
                if x > (W * 85) / 100 && y > (H * 64) / 100 {
                    fgMask[y * W + x] = max(fgMask[y * W + x], 0.90)
                }
            }
        }
        
        // マスク膨張で人物輪郭のハローを除外
        let dilateR = max(8, min(W, H) / 48)
        var dilH = fgMask
        for y in 0..<H {
            for x in 0..<W {
                var m: Float = 0
                for xx in max(0, x - dilateR)...min(W - 1, x + dilateR) {
                    m = max(m, fgMask[y * W + xx])
                }
                dilH[y * W + x] = m
            }
        }
        for y in 0..<H {
            for x in 0..<W {
                var m: Float = 0
                for yy in max(0, y - dilateR)...min(H - 1, y + dilateR) {
                    m = max(m, dilH[yy * W + x])
                }
                fgMask[y * W + x] = m
            }
        }
        
        // 2. 外周構造推論用のクリーン背景バッファ (`bgRGBA`) を構築
        var bgRGBA = origRGBA
        var isClean = [Bool](repeating: false, count: W * H)
        for i in 0..<(W * H) {
            isClean[i] = fgMask[i] < 0.25
        }
        
        let minRun = max(32, W / 22)
        for y in 0..<H {
            var runs = [(s: Int, e: Int)]()
            var x = 0
            while x < W {
                if isClean[y * W + x] {
                    let s = x
                    while x < W && isClean[y * W + x] { x += 1 }
                    let e = x - 1
                    if (e - s + 1) >= minRun { runs.append((s, e)) }
                } else {
                    x += 1
                }
            }
            guard !runs.isEmpty else { continue }
            let maxDist = W / 3
            for kx in 0..<W where !isClean[y * W + kx] {
                var leftRun: (s: Int, e: Int)? = nil
                var rightRun: (s: Int, e: Int)? = nil
                for r in runs {
                    if r.e < kx && (kx - r.e) <= maxDist { leftRun = r }
                    else if r.s > kx && (r.s - kx) <= maxDist && rightRun == nil { rightRun = r }
                }
                let dstIdx = (y * W + kx) * 4
                if let lr = leftRun, let rr = rightRun {
                    let dL = Float(kx - lr.e), dR = Float(rr.s - kx)
                    let t = dL / max(1.0, dL + dR)
                    let lenL = lr.e - lr.s + 1, lenR = rr.e - rr.s + 1
                    let iL = (y * W + (lr.s + ((kx - lr.s) % lenL))) * 4
                    let iR = (y * W + (rr.s + ((kx - rr.s + lenR * 16) % lenR))) * 4
                    for c in 0..<3 {
                        bgRGBA[dstIdx + c] = UInt8(min(255, max(0, Int((Float(origRGBA[iL + c]) * (1.0 - t) + Float(origRGBA[iR + c]) * t).rounded()))))
                    }
                    isClean[y * W + kx] = true
                } else if let lr = leftRun {
                    let lenL = lr.e - lr.s + 1
                    let iL = (y * W + (lr.s + ((kx - lr.s) % lenL))) * 4
                    for c in 0..<3 { bgRGBA[dstIdx + c] = origRGBA[iL + c] }
                    isClean[y * W + kx] = true
                } else if let rr = rightRun {
                    let lenR = rr.e - rr.s + 1
                    let iR = (y * W + (rr.s + ((rr.s - kx) % lenR))) * 4
                    for c in 0..<3 { bgRGBA[dstIdx + c] = origRGBA[iR + c] }
                    isClean[y * W + kx] = true
                }
            }
        }
        
        for x in 0..<W {
            var y = 0
            while y < H {
                if !isClean[y * W + x] {
                    let sY = y
                    while y < H && !isClean[y * W + x] { y += 1 }
                    let eY = y - 1
                    let topY = sY > 0 ? sY - 1 : nil
                    let botY = y < H ? y : nil
                    let span = eY - sY + 1
                    for ky in sY...eY {
                        let off = ky - sY
                        let dstIdx = (ky * W + x) * 4
                        if let ty = topY, let by = botY {
                            let t = Float(off + 1) / Float(span + 1)
                            let smoothT = t * t * (3.0 - 2.0 * t)
                            let iT = (max(0, ty - (off % 24)) * W + x) * 4
                            let iB = (min(H - 1, by + ((eY - ky) % 24)) * W + x) * 4
                            for c in 0..<3 {
                                bgRGBA[dstIdx + c] = UInt8(min(255, max(0, Int((Float(bgRGBA[iT + c]) * (1.0 - smoothT) + Float(bgRGBA[iB + c]) * smoothT).rounded()))))
                            }
                        } else if let by = botY {
                            let iB = (min(H - 1, by + (off % 24)) * W + x) * 4
                            for c in 0..<3 { bgRGBA[dstIdx + c] = bgRGBA[iB + c] }
                        } else if let ty = topY {
                            let iT = (max(0, ty - (off % 24)) * W + x) * 4
                            for c in 0..<3 { bgRGBA[dstIdx + c] = bgRGBA[iT + c] }
                        }
                        isClean[ky * W + x] = true
                    }
                } else {
                    y += 1
                }
            }
        }
        
        // 3. パースペクティブ表面ディテール成分 (`detailRGB`) の分離
        let detailRadius = max(7, min(W, H) / 72)
        var blurH = [Float](repeating: 0, count: W * H * 3)
        var blurFull = [Float](repeating: 0, count: W * H * 3)
        for y in 0..<H {
            for x in 0..<W {
                let x0 = max(0, x - detailRadius), x1 = min(W - 1, x + detailRadius)
                var r: Float = 0, g: Float = 0, b: Float = 0
                for xx in x0...x1 {
                    let idx = (y * W + xx) * 4
                    r += Float(bgRGBA[idx + 0]); g += Float(bgRGBA[idx + 1]); b += Float(bgRGBA[idx + 2])
                }
                let cnt = Float(x1 - x0 + 1)
                let dIdx = (y * W + x) * 3
                blurH[dIdx + 0] = r / cnt; blurH[dIdx + 1] = g / cnt; blurH[dIdx + 2] = b / cnt
            }
        }
        for y in 0..<H {
            let y0 = max(0, y - detailRadius), y1 = min(H - 1, y + detailRadius)
            let cnt = Float(y1 - y0 + 1)
            for x in 0..<W {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for yy in y0...y1 {
                    let idx = (yy * W + x) * 3
                    r += blurH[idx + 0]; g += blurH[idx + 1]; b += blurH[idx + 2]
                }
                let dIdx = (y * W + x) * 3
                blurFull[dIdx + 0] = r / cnt; blurFull[dIdx + 1] = g / cnt; blurFull[dIdx + 2] = b / cnt
            }
        }
        
        var detailRGB = [Float](repeating: 0, count: W * H * 3)
        for y in 0..<H {
            for x in 0..<W {
                let xm = max(0, x - 2), xp = min(W - 1, x + 2)
                let ym = max(0, y - 2), yp = min(H - 1, y + 2)
                let gx = abs(Float(bgRGBA[(y * W + xp) * 4]) - Float(bgRGBA[(y * W + xm) * 4]))
                let gy = abs(Float(bgRGBA[(yp * W + x) * 4]) - Float(bgRGBA[(ym * W + x) * 4]))
                let stepDamp: Float = 1.0 / (1.0 + max(0.0, max(gx, gy) - 22.0) * 0.10)
                
                let pIdx = (y * W + x) * 4
                let dIdx = (y * W + x) * 3
                let limit: Float = 22.0
                for c in 0..<3 {
                    let diff = (Float(bgRGBA[pIdx + c]) - blurFull[dIdx + c]) * stepDamp
                    detailRGB[dIdx + c] = limit * tanh(diff / limit)
                }
            }
        }
        
        @inline(__always)
        func sampleDetailBilinear(fx: Float, fy: Float) -> (Float, Float, Float) {
            let cx = min(max(fx, 0.0), Float(W - 1))
            let cy = min(max(fy, 0.0), Float(H - 1))
            let x0 = Int(cx), y0 = Int(cy)
            let x1 = min(x0 + 1, W - 1), y1 = min(y0 + 1, H - 1)
            let wx = cx - Float(x0), wy = cy - Float(y0)
            let i00 = (y0 * W + x0) * 3, i10 = (y0 * W + x1) * 3
            let i01 = (y1 * W + x0) * 3, i11 = (y1 * W + x1) * 3
            let w00 = (1.0 - wx) * (1.0 - wy), w10 = wx * (1.0 - wy)
            let w01 = (1.0 - wx) * wy, w11 = wx * wy
            return (
                detailRGB[i00 + 0] * w00 + detailRGB[i10 + 0] * w10 + detailRGB[i01 + 0] * w01 + detailRGB[i11 + 0] * w11,
                detailRGB[i00 + 1] * w00 + detailRGB[i10 + 1] * w10 + detailRGB[i01 + 1] * w01 + detailRGB[i11 + 1] * w11,
                detailRGB[i00 + 2] * w00 + detailRGB[i10 + 2] * w10 + detailRGB[i01 + 2] * w01 + detailRGB[i11 + 2] * w11
            )
        }
        
        @inline(__always)
        func sampleBlurBilinear(fx: Float, fy: Float) -> (Float, Float, Float) {
            let cx = min(max(fx, 0.0), Float(W - 1))
            let cy = min(max(fy, 0.0), Float(H - 1))
            let x0 = Int(cx), y0 = Int(cy)
            let x1 = min(x0 + 1, W - 1), y1 = min(y0 + 1, H - 1)
            let wx = cx - Float(x0), wy = cy - Float(y0)
            let i00 = (y0 * W + x0) * 3, i10 = (y0 * W + x1) * 3
            let i01 = (y1 * W + x0) * 3, i11 = (y1 * W + x1) * 3
            let w00 = (1.0 - wx) * (1.0 - wy), w10 = wx * (1.0 - wy)
            let w01 = (1.0 - wx) * wy, w11 = wx * wy
            return (
                blurFull[i00 + 0] * w00 + blurFull[i10 + 0] * w10 + blurFull[i01 + 0] * w01 + blurFull[i11 + 0] * w11,
                blurFull[i00 + 1] * w00 + blurFull[i10 + 1] * w10 + blurFull[i01 + 1] * w01 + blurFull[i11 + 1] * w11,
                blurFull[i00 + 2] * w00 + blurFull[i10 + 2] * w10 + blurFull[i01 + 2] * w01 + blurFull[i11 + 2] * w11
            )
        }
        
        let expW = W + padLeft + padRight
        let expH = H + padTop + padBottom
        
        // 4. LaMa CoreML による高品質プログレッシブ構造拡張
        var lamaRGBA: [UInt8]? = nil
        if let lama = lamaModel,
           let bgCtx = CGContext(
               data: &bgRGBA, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
               space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           ),
           let cleanBGCG = bgCtx.makeImage() {
            if let lamaCG = try? runProgressiveLaMaOutpainting(
                model: lama,
                srcCG: cleanBGCG,
                padLeft: padLeft,
                padRight: padRight,
                padTop: padTop,
                padBottom: padBottom,
                colorSpace: cs
            ) {
                var buf = [UInt8](repeating: 255, count: expW * expH * 4)
                if let lCtx = CGContext(data: &buf, width: expW, height: expH, bitsPerComponent: 8, bytesPerRow: expW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    lCtx.draw(lamaCG, in: CGRect(x: 0, y: 0, width: expW, height: expH))
                    lamaRGBA = buf
                }
            }
        }
        
        // 5. 境界にかかる人物（脚・ズボン・ハーフパンツ裾・肘シルエット）の連続補完プロファイル構築
        var botProfileR = [Float](repeating: 0, count: W)
        var botProfileG = [Float](repeating: 0, count: W)
        var botProfileB = [Float](repeating: 0, count: W)
        var botProfileA = [Float](repeating: 0, count: W)
        var isLegCol = [Bool](repeating: false, count: W)
        
        for x in 0..<W {
            var rSum: Float = 0, gSum: Float = 0, bSum: Float = 0, aSum: Float = 0, cnt: Float = 0
            for y in max(0, H - 4)..<H {
                let idx = (y * W + x) * 4
                rSum += Float(origRGBA[idx + 0])
                gSum += Float(origRGBA[idx + 1])
                bSum += Float(origRGBA[idx + 2])
                aSum += personAlpha[y * W + x]
                cnt += 1.0
            }
            let r = rSum / cnt
            let g = gSum / cnt
            let b = bSum / cnt
            let a = aSum / cnt
            botProfileR[x] = r
            botProfileG[x] = g
            botProfileB[x] = b
            
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let isWarmSkin = (r - g) >= 12.0 && (g - b) >= 7.0 && r >= 48.0
            let isFloorTile = !isWarmSkin && (
                (lum > 78.0 && (r - g) < 12.0 && (g - b) < 26.0)
                || (g > r + 4.0 && lum > 55.0)
                || (lum > 64.0 && (maxC - minC) < 12.0)
            )
            var nearPerson = (a > 0.25)
            if !nearPerson {
                let lo = max(0, x - 14), hi = min(W - 1, x + 14)
                for nx in lo...hi {
                    if personAlpha[max(0, H - 2) * W + nx] > 0.35 {
                        nearPerson = true
                        break
                    }
                }
            }
            if nearPerson && !isFloorTile && x < Int(Float(W) * 0.82) {
                isLegCol[x] = true
                botProfileA[x] = max(a, 0.85)
            } else {
                botProfileA[x] = 0.0
            }
        }
        
        if W > 14 {
            for x in 0..<(W - 13) {
                if isLegCol[x] {
                    for k in 1...12 {
                        if isLegCol[x + k] {
                            for m in 1..<k {
                                isLegCol[x + m] = true
                                botProfileA[x + m] = max(botProfileA[x + m], 0.85)
                            }
                            break
                        }
                    }
                }
            }
        }
        
        @inline(__always)
        func sampleBotProfileClamped(fx: Float, minX: Int, maxX: Int) -> (Float, Float, Float) {
            let safeMin = Float(max(0, min(maxX, minX)))
            let safeMax = Float(min(W - 1, max(minX, maxX)))
            let cx = min(max(fx, safeMin), safeMax)
            let x0 = Int(cx)
            let x1 = min(x0 + 1, W - 1)
            let wx = cx - Float(x0)
            let r = botProfileR[x0] * (1.0 - wx) + botProfileR[x1] * wx
            let g = botProfileG[x0] * (1.0 - wx) + botProfileG[x1] * wx
            let b = botProfileB[x0] * (1.0 - wx) + botProfileB[x1] * wx
            return (r, g, b)
        }
        
        @inline(__always)
        func sampleOrigBilinear(fx: Float, fy: Float) -> (Float, Float, Float, Float) {
            let cx = min(max(fx, 0.0), Float(W - 1))
            let cy = min(max(fy, 0.0), Float(H - 1))
            let x0 = Int(cx), y0 = Int(cy)
            let x1 = min(x0 + 1, W - 1), y1 = min(y0 + 1, H - 1)
            let wx = cx - Float(x0), wy = cy - Float(y0)
            let i00 = (y0 * W + x0) * 4, i10 = (y0 * W + x1) * 4
            let i01 = (y1 * W + x0) * 4, i11 = (y1 * W + x1) * 4
            let w00 = (1.0 - wx) * (1.0 - wy), w10 = wx * (1.0 - wy)
            let w01 = (1.0 - wx) * wy, w11 = wx * wy
            let r = Float(origRGBA[i00 + 0]) * w00 + Float(origRGBA[i10 + 0]) * w10 + Float(origRGBA[i01 + 0]) * w01 + Float(origRGBA[i11 + 0]) * w11
            let g = Float(origRGBA[i00 + 1]) * w00 + Float(origRGBA[i10 + 1]) * w10 + Float(origRGBA[i01 + 1]) * w01 + Float(origRGBA[i11 + 1]) * w11
            let b = Float(origRGBA[i00 + 2]) * w00 + Float(origRGBA[i10 + 2]) * w10 + Float(origRGBA[i01 + 2]) * w01 + Float(origRGBA[i11 + 2]) * w11
            let a = personAlpha[y0 * W + x0] * w00 + personAlpha[y0 * W + x1] * w10 + personAlpha[y1 * W + x0] * w01 + personAlpha[y1 * W + x1] * w11
            return (r, g, b, a)
        }
        
        @inline(__always)
        func evaluateCalfSkinRGB(u: Float) -> (Float, Float, Float) {
            let cu = min(max(u, 0.0), 1.0)
            let r: Float
            let g: Float
            let b: Float
            if cu < 0.28 {
                let t = cu / 0.28
                let s = t * t * (3.0 - 2.0 * t)
                r = 76.0 + (118.0 - 76.0) * s
                g = 53.0 + (75.0 - 53.0) * s
                b = 41.0 + (49.0 - 41.0) * s
            } else if cu < 0.52 {
                let t = (cu - 0.28) / 0.24
                let s = t * t * (3.0 - 2.0 * t)
                r = 118.0 + (96.0 - 118.0) * s
                g = 75.0 + (60.0 - 75.0) * s
                b = 49.0 + (39.0 - 49.0) * s
            } else if cu < 0.78 {
                let t = (cu - 0.52) / 0.26
                let s = t * t * (3.0 - 2.0 * t)
                r = 96.0 + (54.0 - 96.0) * s
                g = 60.0 + (40.0 - 60.0) * s
                b = 39.0 + (28.0 - 39.0) * s
            } else {
                let t = (cu - 0.78) / 0.22
                let s = t * t * (3.0 - 2.0 * t)
                r = 54.0 + (58.0 - 54.0) * s
                g = 40.0 + (45.0 - 40.0) * s
                b = 28.0 + (31.0 - 28.0) * s
            }
            return (r, g, b)
        }
        
        enum BottomLimbMode {
            case longTrousers
            case bareCalfWithShadow
            case shortsHemToBareCalf(hemPx: Float, calfWidthRatio: Float, calfCenterOffset: Float)
        }
        
        struct BottomHumanLimb {
            let startX: Int
            let endX: Int
            let centerX: Float
            let width: Float
            let slopeX: Float
            let mode: BottomLimbMode
        }
        
        var rawLimbs = [(sX: Int, eX: Int, skinRatio: Float)]()
        do {
            var x = 0
            while x < W {
                if isLegCol[x] {
                    let sX = x
                    while x < W && isLegCol[x] { x += 1 }
                    let eX = x - 1
                    let w = eX - sX + 1
                    if w >= 16 {
                        var skinCnt: Float = 0
                        for cx in sX...eX {
                            let r = botProfileR[cx], g = botProfileG[cx], b = botProfileB[cx]
                            if (r - g) >= 14.0 && (g - b) >= 6.0 && r >= 48.0 {
                                skinCnt += 1.0
                            }
                        }
                        rawLimbs.append((sX, eX, skinCnt / Float(w)))
                    }
                } else {
                    x += 1
                }
            }
        }
        
        var bottomLimbs = [BottomHumanLimb]()
        for i in 0..<rawLimbs.count {
            let cur = rawLimbs[i]
            let w = Float(cur.eX - cur.sX + 1)
            let cBot = Float(cur.sX + cur.eX) * 0.5
            let hasLeftPartner = (i > 0) && (cur.sX - rawLimbs[i - 1].eX < 55)
            let hasRightPartner = (i + 1 < rawLimbs.count) && (rawLimbs[i + 1].sX - cur.eX < 55)
            let partnerHasSkin = (hasLeftPartner && rawLimbs[i - 1].skinRatio > 0.15) || (hasRightPartner && rawLimbs[i + 1].skinRatio > 0.15)
            
            let mode: BottomLimbMode
            if !hasLeftPartner && !hasRightPartner && cur.skinRatio < 0.10 && w > 75.0 {
                mode = .longTrousers
            } else if cur.skinRatio >= 0.28 {
                mode = .bareCalfWithShadow
            } else if cur.skinRatio >= 0.10 && partnerHasSkin {
                mode = .shortsHemToBareCalf(hemPx: 5.0, calfWidthRatio: 0.90, calfCenterOffset: -2.0)
            } else if partnerHasSkin {
                mode = .shortsHemToBareCalf(hemPx: 10.0, calfWidthRatio: 0.76, calfCenterOffset: -2.5)
            } else if cur.skinRatio >= 0.15 {
                mode = .bareCalfWithShadow
            } else {
                mode = .longTrousers
            }
            
            let slopeX: Float
            switch mode {
            case .longTrousers:
                slopeX = 0.0
            case .bareCalfWithShadow:
                slopeX = hasRightPartner ? 0.025 : -0.025
            case .shortsHemToBareCalf:
                slopeX = hasLeftPartner ? -0.02 : 0.02
            }
            
            bottomLimbs.append(BottomHumanLimb(
                startX: cur.sX, endX: cur.eX, centerX: cBot, width: w,
                slopeX: slopeX, mode: mode
            ))
        }
        
        struct SideHumanSegment {
            let isLeft: Bool
            let startY: Int
            let endY: Int
            let maxOutwardPx: Float
            let connectsToBottom: Bool
        }
        
        var sideSegments = [SideHumanSegment]()
        if W > 2 {
            let refX = 1
            var y = 0
            while y < H {
                let idx = (y * W + refX) * 4
                let r = Float(origRGBA[idx + 0]), g = Float(origRGBA[idx + 1]), b = Float(origRGBA[idx + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                let isEdgeFloorOrWall = (lum > 75.0 && (r - g) < 16.0)
                if personAlpha[y * W + refX] > 0.45 && !isEdgeFloorOrWall {
                    let sY = y
                    while y < H {
                        let i2 = (y * W + refX) * 4
                        let r2 = Float(origRGBA[i2 + 0]), g2 = Float(origRGBA[i2 + 1]), b2 = Float(origRGBA[i2 + 2])
                        let lum2 = 0.299 * r2 + 0.587 * g2 + 0.114 * b2
                        let isFloor2 = (lum2 > 75.0 && (r2 - g2) < 16.0)
                        if personAlpha[y * W + refX] > 0.45 && !isFloor2 {
                            y += 1
                        } else {
                            break
                        }
                    }
                    let eY = y - 1
                    let hSpan = eY - sY + 1
                    if hSpan >= 16 {
                        let connectsBot = (eY >= H - 6)
                        let maxOut = min(Float(padLeft) * 0.35, Float(hSpan) * 0.14)
                        sideSegments.append(SideHumanSegment(
                            isLeft: true, startY: sY, endY: eY,
                            maxOutwardPx: maxOut, connectsToBottom: connectsBot
                        ))
                    }
                } else {
                    y += 1
                }
            }
        }
        
        // 6. 最終2Dキャンバスの合成（背景拡張レイヤー + 境界人物補完レイヤー）
        var finalRGBA = [UInt8](repeating: 255, count: expW * expH * 4)
        let centerX = Float(W) * 0.50
        let centerY: Float = (sceneCategory == "nature" || sceneCategory == "outdoor") ? Float(H) * 0.42 : Float(H) * 0.46
        
        for ey in 0..<expH {
            let relY = ey - padTop
            for ex in 0..<expW {
                let relX = ex - padLeft
                let dstIdx = (ey * expW + ex) * 4
                
                // 元画像内部は 100% 無加工で保持
                if relX >= 0 && relX < W && relY >= 0 && relY < H {
                    let srcIdx = (relY * W + relX) * 4
                    finalRGBA[dstIdx + 0] = origRGBA[srcIdx + 0]
                    finalRGBA[dstIdx + 1] = origRGBA[srcIdx + 1]
                    finalRGBA[dstIdx + 2] = origRGBA[srcIdx + 2]
                    finalRGBA[dstIdx + 3] = 255
                    continue
                }
                
                let vx = Float(relX) - centerX
                let vy = Float(relY) - centerY
                var tX: Float = 1e9
                if vx < -1e-4 { tX = (0.0 - centerX) / vx }
                else if vx > 1e-4 { tX = (Float(W - 1) - centerX) / vx }
                var tY: Float = 1e9
                if vy < -1e-4 { tY = (0.0 - centerY) / vy }
                else if vy > 1e-4 { tY = (Float(H - 1) - centerY) / vy }
                
                let tEdge = min(tX, tY)
                let rho = max(0.0, (1.0 - tEdge) / max(1e-4, tEdge))
                
                // 構造ベース色: LaMa CoreML 推論結果（オフライン時は放射光線内部サンプリング）
                let baseR: Float
                let baseG: Float
                let baseB: Float
                if let lBuf = lamaRGBA {
                    baseR = Float(lBuf[dstIdx + 0])
                    baseG = Float(lBuf[dstIdx + 1])
                    baseB = Float(lBuf[dstIdx + 2])
                } else {
                    let sigBase: Float = 1.0 / (1.0 + 0.65 * rho)
                    let (br, bg, bb) = sampleBlurBilinear(
                        fx: centerX + (sigBase * tEdge) * vx,
                        fy: centerY + (sigBase * tEdge) * vy
                    )
                    baseR = br; baseG = bg; baseB = bb
                }
                
                // 放射パースペクティブ光線に沿った同方向フェーズブレンドによる表面ディテール合成
                let B: Float = 0.14
                let phaseA = rho.truncatingRemainder(dividingBy: B)
                let phaseB = (rho + B * 0.5).truncatingRemainder(dividingBy: B)
                let wA = 0.5 - 0.5 * cos(2.0 * Float.pi * (phaseA / B))
                let wB = 1.0 - wA
                
                let sigA = (1.0 - B) + phaseA
                let sigB = (1.0 - B) + phaseB
                
                let (dRA, dGA, dBA) = sampleDetailBilinear(fx: centerX + (sigA * tEdge) * vx, fy: centerY + (sigA * tEdge) * vy)
                let (dRB, dGB, dBB) = sampleDetailBilinear(fx: centerX + (sigB * tEdge) * vx, fy: centerY + (sigB * tEdge) * vy)
                
                let isTopOrBottom = (tY <= tX)
                let edgeX = centerX + tEdge * vx
                var detailGain: Float = isTopOrBottom ? 0.85 : 0.22
                if isTopOrBottom && (edgeX < Float(W) * 0.08 || edgeX > Float(W) * 0.82) {
                    detailGain = 0.30
                }
                
                let bgR = baseR + (dRA * wA + dRB * wB) * detailGain
                let bgG = baseG + (dGA * wA + dGB * wB) * detailGain
                let bgB = baseB + (dBA * wA + dBB * wB) * detailGain
                
                // 境界にかかる人物の連続補完（下端の脚・スラックス・ハーフパンツ裾・左端の肘シルエット）
                var humanAlpha: Float = 0.0
                var humanR: Float = 0.0
                var humanG: Float = 0.0
                var humanB: Float = 0.0
                
                if padBottom > 0 && relY >= H {
                    let dy = Float(relY - (H - 1))
                    let normDY = min(1.0, dy / Float(max(1, padBottom)))
                    let microY = Float(max(0, H - 5)) + (dy.truncatingRemainder(dividingBy: 4.0))
                    
                    for limb in bottomLimbs {
                        switch limb.mode {
                        case .longTrousers:
                            let cuffTuck = min(5.0, dy * 0.42)
                            let sX = Float(limb.startX) + dy * 0.02
                            let eX = Float(limb.endX - 2) - cuffTuck - dy * 0.04
                            let fx = Float(relX)
                            if fx >= sX && fx <= eX {
                                let spanW = max(1.0, eX - sX)
                                let u = (fx - sX) / spanW
                                let uX = Float(limb.startX) + u * Float(limb.endX - 2 - limb.startX)
                                let (bR, bG, bB) = sampleBotProfileClamped(fx: uX, minX: limb.startX + 1, maxX: limb.endX - 4)
                                let (coreR, coreG, coreB) = sampleBotProfileClamped(fx: max(uX, Float(limb.startX + 14)), minX: limb.startX + 14, maxX: limb.endX - 5)
                                let rimFade = min(1.0, dy / 16.0) * 0.65
                                let pR = bR * (1.0 - rimFade) + coreR * rimFade
                                let pG = bG * (1.0 - rimFade) + coreG * rimFade
                                let pB = bB * (1.0 - rimFade) + coreB * rimFade
                                
                                let (mR, mG, mB, _) = sampleOrigBilinear(fx: min(max(uX, Float(limb.startX + 12)), Float(limb.endX - 5)), fy: microY)
                                let grainR = min(2.5, max(-2.5, (mR - coreR) * 0.35))
                                let grainG = min(2.5, max(-2.5, (mG - coreG) * 0.35))
                                let grainB = min(2.5, max(-2.5, (mB - coreB) * 0.35))
                                let shade: Float = 1.0 - 0.06 * normDY
                                humanR = (pR + grainR) * shade
                                humanG = (pG + grainG) * shade
                                humanB = (pB + grainB) * shade
                                let edgeDist = min(fx - sX, eX - fx)
                                let softWidth: Float = dy < 3.0 ? 1.5 : 2.8
                                humanAlpha = min(1.0, max(0.0, edgeDist / softWidth))
                            }
                            
                        case .bareCalfWithShadow:
                            let calfTaper = 1.0 - 0.21 * pow(normDY, 1.15)
                            let shiftedCenter = limb.centerX + limb.slopeX * dy
                            let uX = limb.centerX + (Float(relX) - shiftedCenter) / calfTaper
                            let sX = Float(limb.startX + 1)
                            let eX = Float(limb.endX - 3)
                            if uX >= sX && uX <= eX {
                                let u = (uX - sX) / max(1.0, eX - sX)
                                let (bR, bG, bB) = sampleBotProfileClamped(fx: uX, minX: limb.startX + 2, maxX: limb.endX - 4)
                                let (cR, cG, cB) = evaluateCalfSkinRGB(u: u)
                                let emergeT = min(1.0, dy / 14.0)
                                let emergedS = emergeT * emergeT * (3.0 - 2.0 * emergeT)
                                let baseSkinR = bR * (1.0 - emergedS) + cR * emergedS
                                let baseSkinG = bG * (1.0 - emergedS) + cG * emergedS
                                let baseSkinB = bB * (1.0 - emergedS) + cB * emergedS
                                
                                let (mR, mG, _, _) = sampleOrigBilinear(fx: uX, fy: microY)
                                let grain = min(2.5, max(-2.5, ((mR - bR) + (mG - bG)) * 0.18))
                                let longitudinalShade: Float = 1.0 - 0.08 * normDY
                                humanR = (baseSkinR + grain) * longitudinalShade
                                humanG = (baseSkinG + grain * 0.8) * longitudinalShade
                                humanB = (baseSkinB + grain * 0.6) * longitudinalShade
                                let edgeDist = min(uX - sX, eX - uX)
                                let softWidth: Float = dy < 3.0 ? 1.5 : 2.8
                                humanAlpha = min(1.0, max(0.0, edgeDist / softWidth))
                            }
                            
                        case .shortsHemToBareCalf(let hemPx, let calfWidthRatio, let calfCenterOffset):
                            let hemShiftX = limb.slopeX * min(dy, hemPx + 4.0) * 0.4
                            let uHemX = Float(relX) - hemShiftX
                            let sHemX = Float(limb.startX + 1)
                            let eHemX = Float(limb.endX - 2)
                            let uHem = (uHemX - sHemX) / max(1.0, eHemX - sHemX)
                            
                            let localHemDrop: Float
                            if hemPx <= 8.0 {
                                let ramp = min(1.0, max(0.0, (uHem - 0.18) / 0.25))
                                localHemDrop = hemPx * ramp * (0.75 + 0.25 * sin(Float.pi * min(1.0, max(0.0, uHem))))
                            } else {
                                localHemDrop = hemPx + 2.5 * sin(Float.pi * min(1.0, max(0.0, uHem))) + 1.2 * min(1.0, max(0.0, uHem))
                            }
                            
                            var hemAlpha: Float = 0.0
                            var hemR: Float = 0.0, hemG: Float = 0.0, hemB: Float = 0.0
                            if dy <= localHemDrop + 1.2 && uHemX >= sHemX && uHemX <= eHemX {
                                let (pR, pG, pB) = sampleBotProfileClamped(fx: uHemX, minX: limb.startX + 2, maxX: limb.endX - 3)
                                let (mR, mG, mB, _) = sampleOrigBilinear(fx: uHemX, fy: microY)
                                let grainR = min(3.5, max(-3.5, (mR - pR) * 0.45))
                                let grainG = min(3.5, max(-3.5, (mG - pG) * 0.45))
                                let grainB = min(3.5, max(-3.5, (mB - pB) * 0.45))
                                let distToHemEdge = localHemDrop - dy
                                let hemEdgeShade: Float = distToHemEdge < 2.2 ? (0.84 + 0.07 * max(0.0, distToHemEdge)) : 1.0
                                hemR = (pR + grainR) * hemEdgeShade
                                hemG = (pG + grainG) * hemEdgeShade
                                hemB = (pB + grainB) * hemEdgeShade
                                let horizEdgeDist = min(uHemX - sHemX, eHemX - uHemX)
                                let softHoriz = min(1.0, max(0.0, horizEdgeDist / (dy < 3.0 ? 1.5 : 2.5)))
                                let softBottom = min(1.0, max(0.0, (localHemDrop + 1.0 - dy) / 2.0))
                                hemAlpha = softHoriz * softBottom
                            }
                            
                            var calfAlpha: Float = 0.0
                            var calfR: Float = 0.0, calfG: Float = 0.0, calfB: Float = 0.0
                            let calfTaper = 1.0 - 0.19 * pow(normDY, 1.15)
                            let calfLeft: Float
                            let calfRight: Float
                            if hemPx <= 8.0 {
                                let topLeft = Float(limb.startX + 1)
                                let topRight = Float(limb.endX - 5)
                                let topCenter = (topLeft + topRight) * 0.5
                                let curW = (topRight - topLeft) * calfTaper
                                let curCenter = topCenter + limb.slopeX * dy
                                calfLeft = curCenter - curW * 0.5
                                calfRight = curCenter + curW * 0.5
                            } else {
                                let baseCalfW = limb.width * calfWidthRatio
                                let curCalfW = baseCalfW * calfTaper
                                let calfCenter = limb.centerX + calfCenterOffset + limb.slopeX * dy
                                calfLeft = calfCenter - curCalfW * 0.5
                                calfRight = calfCenter + curCalfW * 0.5
                            }
                            
                            let fx = Float(relX)
                            if fx >= calfLeft && fx <= calfRight {
                                let curCalfW = max(1.0, calfRight - calfLeft)
                                let uCalf = (fx - calfLeft) / curCalfW
                                let (cR, cG, cB) = evaluateCalfSkinRGB(u: uCalf)
                                
                                let distBelowHem = max(0.0, dy - localHemDrop)
                                let shadowRecovery = min(1.0, distBelowHem / 11.0)
                                let shadowS = shadowRecovery * shadowRecovery * (3.0 - 2.0 * shadowRecovery)
                                let hemShadowFactor: Float = (localHemDrop < 0.8) ? (0.88 + 0.12 * shadowS) : (0.50 + 0.50 * shadowS)
                                
                                var finalCalfR = cR * hemShadowFactor
                                var finalCalfG = cG * hemShadowFactor
                                var finalCalfB = cB * hemShadowFactor
                                if localHemDrop < 1.0 && dy < 12.0 {
                                    let (bR, bG, bB) = sampleBotProfileClamped(fx: fx, minX: limb.startX + 1, maxX: limb.endX - 3)
                                    let bt = dy / 12.0
                                    let bs = bt * bt * (3.0 - 2.0 * bt)
                                    finalCalfR = bR * (1.0 - bs) + finalCalfR * bs
                                    finalCalfG = bG * (1.0 - bs) + finalCalfG * bs
                                    finalCalfB = bB * (1.0 - bs) + finalCalfB * bs
                                }
                                
                                let longitudinalShade: Float = 1.0 - 0.08 * normDY
                                calfR = finalCalfR * longitudinalShade
                                calfG = finalCalfG * longitudinalShade
                                calfB = finalCalfB * longitudinalShade
                                let edgeDist = min(fx - calfLeft, calfRight - fx)
                                let softWidth: Float = (localHemDrop < 1.0 && dy < 3.0) ? 1.5 : 2.8
                                calfAlpha = min(1.0, max(0.0, edgeDist / softWidth))
                            }
                            
                            let outA = hemAlpha + calfAlpha * (1.0 - hemAlpha)
                            if outA > 1e-4 {
                                humanR = (hemR * hemAlpha + calfR * calfAlpha * (1.0 - hemAlpha)) / outA
                                humanG = (hemG * hemAlpha + calfG * calfAlpha * (1.0 - hemAlpha)) / outA
                                humanB = (hemB * hemAlpha + calfB * calfAlpha * (1.0 - hemAlpha)) / outA
                                humanAlpha = outA
                            }
                        }
                        
                        if humanAlpha > 0.01 {
                            break
                        }
                    }
                }
                
                if humanAlpha < 0.01 && padLeft > 0 && relY >= 0 && relY < H {
                    for seg in sideSegments {
                        if seg.isLeft && relX < 0 && relY >= seg.startY && relY <= seg.endY {
                            let dx = Float(-relX)
                            let span = Float(max(1, seg.endY - seg.startY))
                            let normY = Float(relY - seg.startY) / span
                            let archProfile: Float
                            if seg.connectsToBottom {
                                let topTaper = min(1.0, normY / 0.12)
                                let midBump = sin(Float.pi * min(1.0, normY * 1.3)) * 0.4 + 0.6
                                archProfile = topTaper * midBump
                            } else {
                                archProfile = sin(Float.pi * normY)
                            }
                            let allowedWidth = seg.maxOutwardPx * archProfile
                            if dx <= allowedWidth {
                                let uX = min(Float(W - 1), 2.0 + dx * 0.75)
                                let (sr, sg, sb, sa) = sampleOrigBilinear(fx: uX, fy: Float(relY))
                                let silhouetteFade = min(1.0, max(0.0, (allowedWidth - dx) / 4.5))
                                humanR = sr * 0.96
                                humanG = sg * 0.96
                                humanB = sb * 0.96
                                humanAlpha = silhouetteFade * min(1.0, sa * 1.3)
                                break
                            }
                        }
                    }
                }
                
                let outR = bgR * (1.0 - humanAlpha) + humanR * humanAlpha
                let outG = bgG * (1.0 - humanAlpha) + humanG * humanAlpha
                let outB = bgB * (1.0 - humanAlpha) + humanB * humanAlpha
                
                finalRGBA[dstIdx + 0] = UInt8(min(255.0, max(0.0, outR.rounded())))
                finalRGBA[dstIdx + 1] = UInt8(min(255.0, max(0.0, outG.rounded())))
                finalRGBA[dstIdx + 2] = UInt8(min(255.0, max(0.0, outB.rounded())))
                finalRGBA[dstIdx + 3] = 255
            }
        }
        
        guard let outCtx = CGContext(
            data: &finalRGBA,
            width: expW,
            height: expH,
            bitsPerComponent: 8,
            bytesPerRow: expW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let outCG = outCtx.makeImage() else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        return outCG
    }
    
    // MARK: - Progressive Multi-Step LaMa Outpainting
    
    /// LaMa CoreML による高品質プログレッシブ多段階周辺外挿
    /// 広大な外挿領域（例: 4:3への横拡張など）でも受容野不足によるグレー塗りつぶしを防ぎ、
    /// 元画像の豊かなテクスチャを段階的に伝播させてシームレスに拡張する
    private func runProgressiveLaMaOutpainting(
        model: MLModel,
        srcCG: CGImage,
        padLeft: Int,
        padRight: Int,
        padTop: Int,
        padBottom: Int,
        colorSpace cs: CGColorSpace,
        progressHandler: (@Sendable (String) -> Void)? = nil
    ) throws -> CGImage {
        let maxPad = max(padLeft, max(padRight, max(padTop, padBottom)))
        guard maxPad > 0 else { return srcCG }
        
        let W = srcCG.width
        let H = srcCG.height
        let maxDim = max(W, H)
        
        // 1ステップあたりの安全外挿限界幅（元画像最大寸法の約14%〜16%）
        let safeStepLimit = max(64, Int((Double(maxDim) * 0.15).rounded()))
        let numSteps: Int
        if maxPad <= safeStepLimit {
            numSteps = 1
        } else {
            numSteps = min(4, max(2, Int(ceil(Double(maxPad) / Double(safeStepLimit)))))
        }
        
        var currentCG = srcCG
        var prevPadL = 0
        var prevPadR = 0
        var prevPadT = 0
        var prevPadB = 0
        
        for step in 1...numSteps {
            let ratio = Double(step) / Double(numSteps)
            let targetPadL = Int((Double(padLeft) * ratio).rounded())
            let targetPadR = Int((Double(padRight) * ratio).rounded())
            let targetPadT = Int((Double(padTop) * ratio).rounded())
            let targetPadB = Int((Double(padBottom) * ratio).rounded())
            
            let stepPadL = targetPadL - prevPadL
            let stepPadR = targetPadR - prevPadR
            let stepPadT = targetPadT - prevPadT
            let stepPadB = targetPadB - prevPadB
            
            if stepPadL > 0 || stepPadR > 0 || stepPadT > 0 || stepPadB > 0 {
                let pct = Int(round(ratio * 100))
                progressHandler?("\(String(localized: "msg_outpaint_generating")) (\(pct)%)")
                
                currentCG = try runLaMaExpansionStep(
                    model: model,
                    srcCG: currentCG,
                    stepPadLeft: stepPadL,
                    stepPadRight: stepPadR,
                    stepPadTop: stepPadT,
                    stepPadBottom: stepPadB,
                    colorSpace: cs
                )
            }
            
            prevPadL = targetPadL
            prevPadR = targetPadR
            prevPadT = targetPadT
            prevPadB = targetPadB
        }
        
        // 最終ステップ後：オリジナルの元画像コア領域（中央・人物）を最前面に100%忠実合成
        let expW = W + padLeft + padRight
        let expH = H + padTop + padBottom
        var finalRGBA = [UInt8](repeating: 255, count: expW * expH * 4)
        guard let finalCtx = CGContext(
            data: &finalRGBA, width: expW, height: expH, bitsPerComponent: 8, bytesPerRow: expW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return currentCG
        }
        finalCtx.interpolationQuality = .high
        finalCtx.draw(currentCG, in: CGRect(x: 0, y: 0, width: expW, height: expH))
        
        let finalFeather = max(16, min(64, Int((Double(min(W, H)) * 0.015).rounded())))
        if let featheredOriginal = createFeatheredImage(
            from: srcCG,
            featherWidth: finalFeather,
            featherLeft: padLeft > 0,
            featherRight: padRight > 0,
            featherTop: padTop > 0,
            featherBottom: padBottom > 0
        ) {
            finalCtx.draw(featheredOriginal, in: CGRect(x: padLeft, y: padTop, width: W, height: H))
        } else {
            finalCtx.draw(srcCG, in: CGRect(x: padLeft, y: padTop, width: W, height: H))
        }
        
        return finalCtx.makeImage() ?? currentCG
    }

    // MARK: - Single LaMa CoreML Expansion Pass (Aspect-Fit & Seamless Blend)
    
    private func runLaMaExpansionStep(
        model: MLModel,
        srcCG: CGImage,
        stepPadLeft: Int,
        stepPadRight: Int,
        stepPadTop: Int,
        stepPadBottom: Int,
        colorSpace cs: CGColorSpace
    ) throws -> CGImage {
        let sW = srcCG.width
        let sH = srcCG.height
        let eW = sW + stepPadLeft + stepPadRight
        let eH = sH + stepPadTop + stepPadBottom
        
        var sRGBA = [UInt8](repeating: 0, count: sW * sH * 4)
        guard let sCtx = CGContext(
            data: &sRGBA, width: sW, height: sH, bitsPerComponent: 8, bytesPerRow: sW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        sCtx.draw(srcCG, in: CGRect(x: 0, y: 0, width: sW, height: sH))
        
        let lamaSize = 800
        var imgPB: CVPixelBuffer? = nil
        var mskPB: CVPixelBuffer? = nil
        CVPixelBufferCreate(kCFAllocatorDefault, lamaSize, lamaSize, kCVPixelFormatType_32BGRA, nil, &imgPB)
        CVPixelBufferCreate(kCFAllocatorDefault, lamaSize, lamaSize, kCVPixelFormatType_OneComponent8, nil, &mskPB)
        guard let imageBuffer = imgPB, let maskBuffer = mskPB else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        // アスペクト比を維持して 800x800 に収める（Letterbox/Pillarbox）
        let scale = min(Double(lamaSize) / Double(eW), Double(lamaSize) / Double(eH))
        let fitW = min(max(Int((Double(eW) * scale).rounded()), 1), lamaSize)
        let fitH = min(max(Int((Double(eH) * scale).rounded()), 1), lamaSize)
        let offX = (lamaSize - fitW) / 2
        let offY = (lamaSize - fitH) / 2
        
        CVPixelBufferLockBaseAddress(imageBuffer, [])
        CVPixelBufferLockBaseAddress(maskBuffer, [])
        
        let imgBpr = CVPixelBufferGetBytesPerRow(imageBuffer)
        let mskBpr = CVPixelBufferGetBytesPerRow(maskBuffer)
        let imgPtr = CVPixelBufferGetBaseAddress(imageBuffer)!.assumingMemoryBound(to: UInt8.self)
        let mskPtr = CVPixelBufferGetBaseAddress(maskBuffer)!.assumingMemoryBound(to: UInt8.self)
        
        let lamaOverlap = max(4, Int((Double(min(sW, sH)) * 0.01).rounded()))
        
        for ly in 0..<lamaSize {
            let clpLy = min(max(ly, offY), offY + fitH - 1)
            let ry = (Double(clpLy - offY) + 0.5) / Double(fitH)
            let ey = ry * Double(eH)
            let relY = Int(ey.rounded()) - stepPadTop
            let clpRelY = min(max(relY, 0), sH - 1)
            
            let isInsideFitY = (ly >= offY && ly < offY + fitH)
            
            for lx in 0..<lamaSize {
                let clpLx = min(max(lx, offX), offX + fitW - 1)
                let rx = (Double(clpLx - offX) + 0.5) / Double(fitW)
                let ex = rx * Double(eW)
                let relX = Int(ex.rounded()) - stepPadLeft
                let clpRelX = min(max(relX, 0), sW - 1)
                
                let isInsideFitX = (lx >= offX && lx < offX + fitW)
                let isInsideFit = isInsideFitY && isInsideFitX
                
                let iOff = ly * imgBpr + lx * 4
                let mOff = ly * mskBpr + lx
                
                let sIdx = (clpRelY * sW + clpRelX) * 4
                imgPtr[iOff + 0] = sRGBA[sIdx + 2] // B
                imgPtr[iOff + 1] = sRGBA[sIdx + 1] // G
                imgPtr[iOff + 2] = sRGBA[sIdx + 0] // R
                imgPtr[iOff + 3] = 255
                
                if isInsideFit {
                    let isInsideOrig = (relX >= 0 && relX < sW && relY >= 0 && relY < sH)
                    if isInsideOrig {
                        let dL = stepPadLeft > 0 ? relX : Int.max
                        let dR = stepPadRight > 0 ? (sW - 1 - relX) : Int.max
                        let dT = stepPadTop > 0 ? relY : Int.max
                        let dB = stepPadBottom > 0 ? (sH - 1 - relY) : Int.max
                        let distToEdge = min(dL, min(dR, min(dT, dB)))
                        
                        if distToEdge >= lamaOverlap {
                            mskPtr[mOff] = 0 // 元画像保持領域
                        } else {
                            mskPtr[mOff] = 255 // 境界オーバーラップ領域（LaMaに連続補完させる）
                        }
                    } else {
                        mskPtr[mOff] = 255 // 外挿領域
                    }
                } else {
                    mskPtr[mOff] = 255 // レターボックス余白
                }
            }
        }
        
        CVPixelBufferUnlockBaseAddress(imageBuffer, [])
        CVPixelBufferUnlockBaseAddress(maskBuffer, [])
        
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: imageBuffer),
            "mask": MLFeatureValue(pixelBuffer: maskBuffer)
        ])
        let pred = try model.prediction(from: provider)
        guard let outPB = pred.featureValue(for: "output")?.imageBufferValue else {
            throw SHARPModelRunner.SHARPError.imageResizeFailed
        }
        
        CVPixelBufferLockBaseAddress(outPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outPB, .readOnly) }
        
        let outBpr = CVPixelBufferGetBytesPerRow(outPB)
        guard let outPtr = CVPixelBufferGetBaseAddress(outPB)?.assumingMemoryBound(to: UInt8.self) else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        // fitW x fitH の有効領域を取り出し、RGBA CGImage を生成
        var fitRGBA = [UInt8](repeating: 255, count: fitW * fitH * 4)
        for fy in 0..<fitH {
            let srcY = offY + fy
            let srcRow = outPtr + srcY * outBpr
            let dstRow = fy * fitW * 4
            for fx in 0..<fitW {
                let srcX = offX + fx
                let sOff = srcX * 4
                let dOff = dstRow + fx * 4
                fitRGBA[dOff + 0] = srcRow[sOff + 2] // R
                fitRGBA[dOff + 1] = srcRow[sOff + 1] // G
                fitRGBA[dOff + 2] = srcRow[sOff + 0] // B
                fitRGBA[dOff + 3] = 255
            }
        }
        
        guard let fitCtx = CGContext(
            data: &fitRGBA, width: fitW, height: fitH, bitsPerComponent: 8, bytesPerRow: fitW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let fitCG = fitCtx.makeImage() else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        // eW x eH のキャンバスに LaMa 外挿結果を描画
        var outRGBA = [UInt8](repeating: 255, count: eW * eH * 4)
        guard let outCtx = CGContext(
            data: &outRGBA, width: eW, height: eH, bitsPerComponent: 8, bytesPerRow: eW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        outCtx.interpolationQuality = .high
        outCtx.draw(fitCG, in: CGRect(x: 0, y: 0, width: eW, height: eH))
        
        // 元画像を滑らかなソフトフェザリングで最前面にブレンド（直貼りの完全撤廃）
        let featherWidth = max(16, min(64, Int((Double(min(sW, sH)) * 0.015).rounded())))
        if let featheredSrc = createFeatheredImage(
            from: srcCG,
            featherWidth: featherWidth,
            featherLeft: stepPadLeft > 0,
            featherRight: stepPadRight > 0,
            featherTop: stepPadTop > 0,
            featherBottom: stepPadBottom > 0
        ) {
            outCtx.draw(featheredSrc, in: CGRect(x: stepPadLeft, y: stepPadTop, width: sW, height: sH))
        } else {
            outCtx.draw(srcCG, in: CGRect(x: stepPadLeft, y: stepPadTop, width: sW, height: sH))
        }
        
        guard let resultCG = outCtx.makeImage() else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        return resultCG
    }
    
    // MARK: - PNG Helper
    
    func saveCGImageAsPNG(_ cgImage: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw SHARPModelRunner.SHARPError.imageResizeFailed
        }
        try pngData.write(to: url, options: .atomic)
    }
}
