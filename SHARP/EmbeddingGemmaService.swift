import Foundation
import CoreML
import Vision
import Accelerate
import CoreGraphics
import AppKit
import StereoStudioCore

/// EmbeddingGemma 2 のシーン解析結果および自動構成された Outpaint プロンプト情報
struct OutpaintPromptMatch {
    let sceneId: String
    let category: String
    let positivePrompt: String
    let negativePrompt: String
    let similarity: Float
    /// 主要被写体の正規化中心座標 (0.0〜1.0, スマート・リフレーム用)
    let salientCenter: CGPoint
}

struct OutpaintPromptEntry: Codable {
    let id: String
    let category: String
    let query: String
    let keywords: [String]
    let sd_prompt: String
    let negative_prompt: String
}

/// Google DeepMind EmbeddingGemma 2 (Vision Encoder 768-dim / MRL) を用いた
/// ゼロショット背景理解・自動プロンプト推論・スマートリフレーム解析サービス
final class EmbeddingGemmaService {
    static let shared = EmbeddingGemmaService()
    
    private let embeddingDim: Int = 768
    private let inputSize: Int = 448
    
    private var visionModel: MLModel?
    private var loadedModelPath: String = ""
    private var catalog: [OutpaintPromptEntry] = []
    private var precomputedBank: [Float] = [] // count = catalog.count * 768
    
    private init() {
        loadPromptCatalog()
    }
    
    // MARK: - Catalog & Precomputed Matrix Loading
    
    private func loadPromptCatalog() {
        let fm = FileManager.default
        var jsonURL: URL? = Bundle.main.url(forResource: "outpaint_prompt_bank", withExtension: "json")
        if jsonURL == nil {
            let fallback = URL(fileURLWithPath: #file).deletingLastPathComponent().appendingPathComponent("outpaint_prompt_bank.json")
            if fm.fileExists(atPath: fallback.path) {
                jsonURL = fallback
            }
        }
        
        if let url = jsonURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([OutpaintPromptEntry].self, from: data) {
            self.catalog = decoded
        } else {
            self.catalog = [
                OutpaintPromptEntry(
                    id: "default_natural",
                    category: "general",
                    query: "natural seamless background continuation realistic lighting",
                    keywords: ["outdoor", "natural"],
                    sd_prompt: "seamless natural background continuation, realistic ambient lighting, high detail photography",
                    negative_prompt: "frame, border, watermark, text, blurry, artifact"
                )
            ]
        }
        
        // 事前計算済みの 768次元 Float32 バイナリがあればロード
        if let binURL = Bundle.main.url(forResource: "outpaint_prompt_bank", withExtension: "bin") ?? optionalModelSidecarBinURL(),
           let binData = try? Data(contentsOf: binURL) {
            let floatCount = binData.count / MemoryLayout<Float>.size
            if floatCount == catalog.count * embeddingDim {
                precomputedBank = binData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
        }
    }
    
    private func optionalModelSidecarBinURL() -> URL? {
        StudioModelLocator.locateExistingItem(
            relativeSubpath: "Models/outpaint_prompt_bank.bin",
            preferredAppFolder: "SplatStereo"
        )?.url
    }
    
    // MARK: - CoreML Model Loading
    
    /// Vision エンコーダモデルを解放する（プロンプトカタログは軽量なので保持）
    func releaseModel() {
        autoreleasepool {
            visionModel = nil
            loadedModelPath = ""
        }
    }
    
    func loadModelIfNeeded(at path: String) async throws {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
        if visionModel != nil && loadedModelPath == path { return }
        
        let url = URL(fileURLWithPath: path)
        let config = MLModelConfiguration()
        config.computeUnits = .all
        
        let compiledURL: URL
        if url.pathExtension.lowercased() == "mlmodelc" {
            compiledURL = url
        } else {
            let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("SHARPModelCache")
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let target = cacheDir.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).mlmodelc")
            if FileManager.default.fileExists(atPath: target.path) {
                compiledURL = target
            } else {
                let tempCompiled = try await MLModel.compileModel(at: url)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: tempCompiled, to: target)
                compiledURL = target
            }
        }
        
        self.visionModel = try MLModel(contentsOf: compiledURL, configuration: config)
        self.loadedModelPath = path
    }
    
    // MARK: - Zero-Shot Scene Analysis & Prompt Inference
    
    /// 入力画像から EmbeddingGemma 2 (または Vision フォールバック) を用いて最適な背景拡張プロンプトと被写体中心を推論する
    func inferBestOutpaintPrompt(for cgImage: CGImage, modelPath: String = "") async -> OutpaintPromptMatch {
        let salientCenter = detectSalientCenter(in: cgImage)
        
        // 1. EmbeddingGemma 2 CoreML モデルが利用可能な場合は 768次元ベクトルを抽出
        if !modelPath.isEmpty {
            try? await loadModelIfNeeded(at: modelPath)
        }
        
        if let model = visionModel,
           let imageEmbedding = try? extractImageEmbedding(from: cgImage, using: model),
           precomputedBank.count == catalog.count * embeddingDim {
            var bestIndex = 0
            var bestScore: Float = -1.0
            
            for (idx, _) in catalog.enumerated() {
                let offset = idx * embeddingDim
                var dot: Float = 0.0
                imageEmbedding.withUnsafeBufferPointer { imgPtr in
                    precomputedBank.withUnsafeBufferPointer { bankPtr in
                        guard let imgBase = imgPtr.baseAddress,
                              let bankBase = bankPtr.baseAddress?.advanced(by: offset) else { return }
                        // Accelerate vDSP による高速コサイン類似度（内積）計算
                        vDSP_dotpr(imgBase, 1, bankBase, 1, &dot, vDSP_Length(embeddingDim))
                    }
                }
                if dot > bestScore {
                    bestScore = dot
                    bestIndex = idx
                }
            }
            
            let matched = catalog[bestIndex]
            return OutpaintPromptMatch(
                sceneId: matched.id,
                category: matched.category,
                positivePrompt: matched.sd_prompt,
                negativePrompt: matched.negative_prompt,
                similarity: bestScore,
                salientCenter: salientCenter
            )
        }
        
        // 2. モデル未インストール時またはバンク未生成時は Apple Vision 分類 + 周辺輝度解析でゼロショットマッチング
        return classifySceneWithVisionFallback(for: cgImage, salientCenter: salientCenter)
    }
    
    // MARK: - EmbeddingGemma 2 CoreML Feature Extraction
    
    private func extractImageEmbedding(from cgImage: CGImage, using model: MLModel) throws -> [Float] {
        guard let pixelBuffer = createPixelBuffer(from: cgImage, width: inputSize, height: inputSize) else {
            throw NSError(domain: "EmbeddingGemmaService", code: -1, userInfo: nil)
        }
        
        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "image"
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            inputName: MLFeatureValue(pixelBuffer: pixelBuffer)
        ])
        let prediction = try model.prediction(from: provider)
        
        guard let outName = model.modelDescription.outputDescriptionsByName.keys.first,
              let multiArray = prediction.featureValue(for: outName)?.multiArrayValue else {
            throw NSError(domain: "EmbeddingGemmaService", code: -2, userInfo: nil)
        }
        
        let count = min(multiArray.count, embeddingDim)
        let ptr = multiArray.dataPointer.assumingMemoryBound(to: Float.self)
        var vec = Array(UnsafeBufferPointer(start: ptr, count: count))
        
        // L2 正規化 (Accelerate vDSP)
        var sumSq: Float = 0
        vDSP_svesq(vec, 1, &sumSq, vDSP_Length(vec.count))
        let norm = max(sqrt(sumSq), 1e-8)
        var divisor = norm
        vDSP_vsdiv(vec, 1, &divisor, &vec, 1, vDSP_Length(vec.count))
        
        return vec
    }
    
    // MARK: - Vision Saliency & Zero-Shot Fallback
    
    private func detectSalientCenter(in cgImage: CGImage) -> CGPoint {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            if let obs = request.results?.first as? VNSaliencyImageObservation,
               let salientObj = obs.salientObjects?.first {
                let box = salientObj.boundingBox
                return CGPoint(x: box.midX, y: box.midY)
            }
        } catch {}
        return CGPoint(x: 0.5, y: 0.5)
    }
    
    private func classifySceneWithVisionFallback(for cgImage: CGImage, salientCenter: CGPoint) -> OutpaintPromptMatch {
        let classifyReq = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        var topLabels: [(String, Float)] = []
        
        if (try? handler.perform([classifyReq])) != nil,
           let observations = classifyReq.results {
            topLabels = observations.prefix(12).filter { $0.confidence > 0.1 }.map { ($0.identifier.lowercased(), $0.confidence) }
        }
        
        var bestEntry = catalog.first!
        var bestScore: Float = 0.0
        
        for entry in catalog {
            var score: Float = 0.0
            for (label, conf) in topLabels {
                for kw in entry.keywords where label.contains(kw) {
                    score += conf
                }
            }
            if score > bestScore {
                bestScore = score
                bestEntry = entry
            }
        }
        
        return OutpaintPromptMatch(
            sceneId: bestEntry.id,
            category: bestEntry.category,
            positivePrompt: bestEntry.sd_prompt,
            negativePrompt: bestEntry.negative_prompt,
            similarity: max(bestScore, 0.5),
            salientCenter: salientCenter
        )
    }
    
    private func createPixelBuffer(from cgImage: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32ARGB, attrs as CFDictionary, &pixelBuffer
        ) == kCVReturnSuccess, let buffer = pixelBuffer else {
            return nil
        }
        
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return nil }
        
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}
