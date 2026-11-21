import Foundation
import CoreML
import CoreImage
import CoreImage.CIFilterBuiltins
import AppKit
import simd

class SHARPModelRunner: ObservableObject {
    private let modelInputSize: Int = 1536

    @Published var isProcessing: Bool = false
    @Published var progressMessage: String = ""
    @Published var isModelLoaded: Bool = false
    
    private var loadedModelURL: URL? = nil
    private var model: MLModel? {
        didSet {
            isModelLoaded = model != nil
        }
    }

    /// モデルを明示的にアンロードしてメモリを即座に解放する
    @MainActor
    func unloadModel() {
        autoreleasepool {
            self.model = nil
            self.loadedModelURL = nil
        }
    }

    /// SHARP本体と周辺拡張系の全AIモデルを解放する
    @MainActor
    func releaseAllModels() {
        autoreleasepool {
            unloadModel()
            OutpaintRunner.shared.releaseModels()
            DDColorRunner.shared.releaseModel()
            EmbeddingGemmaService.shared.releaseModel()
        }
        print("[SHARPModelRunner] All AI models released from memory successfully.")
    }

    /// 設定「生成後にAIモデルを解放」が有効な場合のみ全モデルを解放する
    @MainActor
    func releaseModelsIfConfigured() {
        let shouldRelease = AppSettings.shared.releaseAIModelsAfterGeneration
        print("[SHARPModelRunner] Checking release: releaseAIModelsAfterGeneration = \(shouldRelease)")
        guard shouldRelease else {
            print("[SHARPModelRunner] Retaining AI models in memory (speed-priority mode).")
            return
        }
        releaseAllModels()
    }

    // MARK: - Model Loading

    func loadModel(at url: URL) async throws {
        // すでに同一URLのモデルがロード済みであれば無駄な再ロードを完全にスキップ
        if let currentURL = loadedModelURL, currentURL == url, model != nil {
            return
        }

        let config = MLModelConfiguration(); config.computeUnits = .all
        var modelURL = url
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue {
            let contents = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            if let found = contents.first(where: { ["mlpackage","mlmodelc","mlmodel"].contains($0.pathExtension.lowercased()) }) {
                modelURL = found
            }
        }
        
        let compiledURL = try await compileModelIfNeeded(at: modelURL)
        
        // 古いモデルの参照を明示的にクリアしてCoreML内部メモリを解放
        await MainActor.run {
            self.model = nil
        }

        let loadedModel: MLModel
        do {
            loadedModel = try MLModel(contentsOf: compiledURL, configuration: config)
        } catch {
            // キャッシュが破損していた場合、自動的にキャッシュを破棄して再コンパイルして復旧する自己修復（Self-Healing）
            print("Corrupt cache detected during model loading: \(error). Deleting \(compiledURL.path) and performing forced re-compilation...")
            if compiledURL.path.contains("SHARPModelCache") {
                try? fm.removeItem(at: compiledURL)
            }
            
            // 強制的に再コンパイルを実行
            let reCompiledURL = try await compileModelIfNeeded(at: modelURL, force: true)
            loadedModel = try MLModel(contentsOf: reCompiledURL, configuration: config)
        }
        
        await MainActor.run {
            self.model = loadedModel
            self.loadedModelURL = url
        }
    }

    private func compileModelIfNeeded(at path: URL, force: Bool = false) async throws -> URL {
        if path.pathExtension.lowercased() == "mlmodelc" { return path }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("SHARPModelCache")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let compiled = temp.appendingPathComponent("\(path.deletingPathExtension().lastPathComponent).mlmodelc")
        
        if !force && FileManager.default.fileExists(atPath: compiled.path) { return compiled }
        
        let tempURL = try await MLModel.compileModel(at: path)
        try? FileManager.default.removeItem(at: compiled)
        try FileManager.default.moveItem(at: tempURL, to: compiled)
        return compiled
    }

    // MARK: - Main Pipeline

    /// メイン処理エントリポイント。
    /// - Parameters:
    ///   - imageURL: 元画像URL（または周辺拡張済み2D画像URL）
    ///   - precomputedOutpaintURL: UIプレビューで事前生成・確認済みの周辺拡張2D画像URL（指定時は再生成せずそのまま使用）
    ///   - decimation: 間引き率 0–1（1.0 = 全点保持）
    ///   - blackPoint: ブラックポイント調整値（負の値で黒を持ち上げる）
    func process(
        imageURL: URL,
        outputPath: URL,
        precomputedOutpaintURL: URL? = nil,
        focalLength: Float? = nil,
        decimation: Float = 1.0,
        blackPoint: Double = 0.0,
        outpaintMode: OutpaintEngineMode? = nil,
        outpaintMargin: Double? = nil
    ) async throws {
        await MainActor.run { self.isProcessing = true; self.progressMessage = String(localized: "msg_processing") }
        defer { Task { @MainActor in self.isProcessing = false } }
        guard let model = self.model else { return }

        let resolvedMode = outpaintMode ?? (OutpaintEngineMode(rawValue: AppSettings.shared.outpaintMode) ?? .off)
        let resolvedMargin = Float(outpaintMargin ?? AppSettings.shared.outpaintMargin)
        let lamaPath = AppSettings.shared.lamaModelPath
        let gemmaPath = AppSettings.shared.embeddingGemmaModelPath

        // ⓪ 周辺拡張2D画像の決定:
        //    - UIプレビューで確認済みの2D拡張画像 (precomputedOutpaintURL) が渡されている場合はそれをそのまま元画像として使用
        //    - バッチ処理等で未生成かつ周辺拡張ONの場合はここで2D拡張画像を生成して使用
        var effectiveImageURL = imageURL
        if let precomputed = precomputedOutpaintURL, FileManager.default.fileExists(atPath: precomputed.path) {
            effectiveImageURL = precomputed
        } else if resolvedMode != .off && (resolvedMargin > 0.001 || AppSettings.shared.outpaintAspectTarget != 0) {
            try Task.checkCancellation()
            let direction = OutpaintDirection(rawValue: AppSettings.shared.outpaintDirection) ?? .both
            let outpaintRes = try await OutpaintRunner.shared.generateOutpaintedImage2D(
                sourceImageURL: imageURL,
                mode: resolvedMode,
                direction: direction,
                aspectTarget: AppSettings.shared.outpaintAspectTarget,
                customAspectWidth: AppSettings.shared.outpaintCustomWidth,
                customAspectHeight: AppSettings.shared.outpaintCustomHeight,
                marginRatio: resolvedMargin,
                colorizeMonochrome: AppSettings.shared.outpaintColorizeMonochrome,
                lamaModelPath: lamaPath,
                embeddingGemmaPath: gemmaPath
            ) { [weak self] msg in
                Task { @MainActor in
                    self?.progressMessage = msg
                }
            }
            effectiveImageURL = outpaintRes.tempFileURL
        }

        // ① 前処理: 入力画像（または周辺拡張済みの2D画像）を通常の1枚の元画像として 1536×1536 にリサイズ
        try Task.checkCancellation()
        await MainActor.run { self.progressMessage = String(localized: "msg_preprocessing_image") }
        let (imageArray, originalWidth, originalHeight) = try autoreleasepool {
            try preprocessImage(
                at: effectiveImageURL,
                blackPoint: blackPoint
            )
        }

        // ② 焦点距離を解決（常に effectiveImageURL の幅を基準として disparity_factor = 1.0 を厳守）
        try Task.checkCancellation()
        let focalLengthPx: Float = focalLength ?? Float(originalWidth)
        print("originalWidth=\(originalWidth), originalHeight=\(originalHeight), focalLengthPx=\(focalLengthPx)")
        
        // ③ 推論: NDC 空間のガウスを取得
        try Task.checkCancellation()
        await MainActor.run { self.progressMessage = String(localized: "msg_running_inference") }
        let gaussiansNDC = try autoreleasepool {
            try predict(
                model: model,
                image: imageArray,
                focalLengthPx: focalLengthPx,
                originalWidth: originalWidth
            )
        }

        // ④ Unproject: NDC 空間 → メトリック空間
        try Task.checkCancellation()
        await MainActor.run { self.progressMessage = String(localized: "msg_correcting_aspect") }
        let gaussians = unprojectGaussians(
            gaussiansNDC,
            focalLengthPx: focalLengthPx,
            originalWidth: originalWidth,
            originalHeight: originalHeight
        )

        // ⑤ PLY 保存: 入力画像サイズの intrinsics で保存
        try Task.checkCancellation()
        await MainActor.run { self.progressMessage = String(localized: "msg_saving_ply") }
        try autoreleasepool {
            try savePLY(
                gaussians: gaussians,
                focalLengthPx: focalLengthPx,
                originalWidth: originalWidth,
                originalHeight: originalHeight,
                to: outputPath,
                decimation: decimation,
                blackPoint: blackPoint
            )
        }

        try Task.checkCancellation()
        await MainActor.run { self.progressMessage = String(localized: "msg_done") }
    }

    // MARK: - Preprocessing

    /// 画像を読み込み、1536×1536 に強制リサイズして MLMultiArray (1,3,H,W) を返す。
    /// Python: F.interpolate(image, size=(1536,1536), mode="bilinear", align_corners=True)
    /// ※ アスペクト比は保持しない（強制スケール）。Python の動作と完全一致させるため。
    private func preprocessImage(at url: URL, blackPoint: Double) throws -> (MLMultiArray, originalWidth: Int, originalHeight: Int) {
        guard let nsImg = NSImage(contentsOf: url),
              let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { throw SHARPError.imageLoadFailed }

        let originalWidth  = cgImg.width
        let originalHeight = cgImg.height

        // 強制スケール（アスペクト比無視） — Python と同じ
        var ciImg  = CIImage(cgImage: cgImg)
        
        if blackPoint != 0.0 {
            // ブラックポイント調整（負の値で黒を持ち上げる）
            // 例: blackPoint = -0.01 の場合、[0, 1] -> [0.01, 1.0] にマップ
            // R' = R * (1.0 + blackPoint) - blackPoint
            let bias = Float(-blackPoint)
            let scale = Float(1.0 + blackPoint)
            
            let matrixFilter = CIFilter.colorMatrix()
            matrixFilter.inputImage = ciImg
            matrixFilter.rVector = CIVector(x: CGFloat(scale), y: 0, z: 0, w: 0)
            matrixFilter.gVector = CIVector(x: 0, y: CGFloat(scale), z: 0, w: 0)
            matrixFilter.bVector = CIVector(x: 0, y: 0, z: CGFloat(scale), w: 0)
            matrixFilter.biasVector = CIVector(x: CGFloat(bias), y: CGFloat(bias), z: CGFloat(bias), w: 0)
            if let output = matrixFilter.outputImage {
                ciImg = output
            }
        }

        let scaleX = CGFloat(modelInputSize) / CGFloat(originalWidth)
        let scaleY = CGFloat(modelInputSize) / CGFloat(originalHeight)
        let scaled = ciImg.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let ctx = CIContext()
        guard let resized = ctx.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: modelInputSize, height: modelInputSize))
        else { throw SHARPError.imageResizeFailed }

        // CGContext でピクセルデータを取得
        let bytesPerRow = modelInputSize * 4
        var pixelData = [UInt8](repeating: 0, count: modelInputSize * bytesPerRow)
        guard let gCtx = CGContext(
            data: &pixelData,
            width: modelInputSize, height: modelInputSize,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw SHARPError.contextCreationFailed }
        gCtx.draw(resized, in: CGRect(x: 0, y: 0, width: modelInputSize, height: modelInputSize))

        // MLMultiArray (1, 3, H, W) — CHW フォーマット、[0,1] 正規化
        let S = modelInputSize
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: S), NSNumber(value: S)], dataType: .float32)
        let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
        let channelStride = S * S
        for y in 0..<S {
            for x in 0..<S {
                let src = y * bytesPerRow + x * 4
                let dst = y * S + x
                ptr[0 * channelStride + dst] = Float(pixelData[src])     / 255.0
                ptr[1 * channelStride + dst] = Float(pixelData[src + 1]) / 255.0
                ptr[2 * channelStride + dst] = Float(pixelData[src + 2]) / 255.0
            }
        }
        return (array, originalWidth, originalHeight)
    }

    // MARK: - Inference

    /// モデル推論。NDC 空間のガウスを返す。
    /// - Parameters:
    ///   - focalLengthPx: 元画像幅基準の焦点距離
    ///   - originalWidth: 元画像幅（disparity_factor 計算に使用）
    private func predict(model: MLModel, image: MLMultiArray, focalLengthPx: Float, originalWidth: Int) throws -> Gaussians3D {
        // disparity_factor = f_px / original_width
        // Python: disparity_factor = torch.tensor([f_px / width])
        // f_px=originalWidth のとき disparity_factor=1.0（学習条件と一致）
        let disparityFactor = focalLengthPx / Float(originalWidth)
        let disp = try MLMultiArray(shape: [1], dataType: .float32)
        disp[0] = NSNumber(value: disparityFactor)

        let inputs = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: image),
            "disparity_factor": MLFeatureValue(multiArray: disp)
        ])
        let res = try model.prediction(from: inputs)
        let names = Array(model.modelDescription.outputDescriptionsByName.keys)

        func find(_ keys: [String]) -> MLMultiArray? {
            let n = names.first { n in keys.contains { k in n.lowercased().contains(k) } }
            return n != nil ? res.featureValue(for: n!)?.multiArrayValue : nil
        }
        guard let m = find(["mean","pos"]),
              let s = find(["singular","scale"]),
              let q = find(["quat","rot"]),
              let c = find(["color","rgb"]),
              let o = find(["opacity","alpha"])
        else { throw SHARPError.outputExtractionFailed }

        return Gaussians3D(meanVectors: m, singularValues: s, quaternions: q, colors: c, opacities: o)
    }

    // MARK: - Unprojection (NDC → Metric space)

    /// NDC 空間のガウスをメトリック空間に変換する。
    ///
    /// Python predict_image() の後処理を完全移植:
    /// ```python
    /// intrinsics_resized = intrinsics.clone()
    /// intrinsics_resized[0] *= 1536 / width   # fx_r = f * 1536/W
    /// intrinsics_resized[1] *= 1536 / height  # fy_r = f * 1536/H
    /// gaussians = unproject_gaussians(gaussians_ndc, eye(4), intrinsics_resized, (1536,1536))
    /// ```
    /// 変換行列 = inv(NDC @ K_r) = diag(W/(2f), H/(2f), 1)
    /// → x *= W/(2f),  y *= H/(2f),  z 不変
    private func unprojectGaussians(
        _ gaussians: Gaussians3D,
        focalLengthPx: Float,
        originalWidth: Int,
        originalHeight: Int,
        internalSize: Int = 1536
    ) -> Gaussians3D {
        let W = Float(originalWidth)
        let H = Float(originalHeight)
        let S = Float(internalSize)
        let f = focalLengthPx

        let fxR   = f * S / W          // fx スケール後
        let fyR   = f * S / H          // fy スケール後
        let scaleX = S / (2.0 * fxR)  // = W / (2f)
        let scaleY = S / (2.0 * fyR)  // = H / (2f)

        let n        = gaussians.count
        let meanPtr  = gaussians.meanVectors.dataPointer.assumingMemoryBound(to: Float.self)
        let scalePtr = gaussians.singularValues.dataPointer.assumingMemoryBound(to: Float.self)
        let quatPtr  = gaussians.quaternions.dataPointer.assumingMemoryBound(to: Float.self)

        guard let newMeans = try? MLMultiArray(shape: gaussians.meanVectors.shape,    dataType: .float32),
              let newSVs   = try? MLMultiArray(shape: gaussians.singularValues.shape, dataType: .float32),
              let newQuats = try? MLMultiArray(shape: gaussians.quaternions.shape,    dataType: .float32)
        else { return gaussians }

        let newMeanPtr = newMeans.dataPointer.assumingMemoryBound(to: Float.self)
        let newSVPtr   = newSVs.dataPointer.assumingMemoryBound(to: Float.self)
        let newQuatPtr = newQuats.dataPointer.assumingMemoryBound(to: Float.self)

        DispatchQueue.concurrentPerform(iterations: n) { i in
            // 平均ベクトルをスケール
            newMeanPtr[i*3+0] = meanPtr[i*3+0] * scaleX
            newMeanPtr[i*3+1] = meanPtr[i*3+1] * scaleY
            newMeanPtr[i*3+2] = meanPtr[i*3+2]  // z 不変

            // 共分散行列を変換して再分解
            let qw = quatPtr[i*4+0], qx = quatPtr[i*4+1]
            let qy = quatPtr[i*4+2], qz = quatPtr[i*4+3]
            let r00 = 1.0 - 2.0*(qy*qy + qz*qz), r01 = 2.0*(qx*qy - qz*qw), r02 = 2.0*(qx*qz + qy*qw)
            let r10 = 2.0*(qx*qy + qz*qw),     r11 = 1.0 - 2.0*(qx*qx + qz*qz), r12 = 2.0*(qy*qz - qx*qw)
            let r20 = 2.0*(qx*qz - qy*qw),     r21 = 2.0*(qy*qz + qx*qw),     r22 = 1.0 - 2.0*(qx*qx + qy*qy)

            let sv0 = scalePtr[i*3+0], sv1 = scalePtr[i*3+1], sv2 = scalePtr[i*3+2]
            let sv0sq = sv0 * sv0, sv1sq = sv1 * sv1, sv2sq = sv2 * sv2

            let c00 = r00*r00*sv0sq + r01*r01*sv1sq + r02*r02*sv2sq
            let c01 = r00*r10*sv0sq + r01*r11*sv1sq + r02*r12*sv2sq
            let c02 = r00*r20*sv0sq + r01*r21*sv1sq + r02*r22*sv2sq
            let c11 = r10*r10*sv0sq + r11*r11*sv1sq + r12*r12*sv2sq
            let c12 = r10*r20*sv0sq + r11*r21*sv1sq + r12*r22*sv2sq
            let c22 = r20*r20*sv0sq + r21*r21*sv1sq + r22*r22*sv2sq

            let cp00 = scaleX * c00 * scaleX
            let cp01 = scaleX * c01 * scaleY
            let cp02 = scaleX * c02 * 1.0
            let cp11 = scaleY * c11 * scaleY
            let cp12 = scaleY * c12 * 1.0
            let cp22 = 1.0 * c22 * 1.0

            let (nq, nsv) = symmetricEigenDecomposition3x3(
                Double(cp00), Double(cp01), Double(cp02),
                Double(cp11), Double(cp12),
                Double(cp22)
            )
            newQuatPtr[i*4+0] = nq.0; newQuatPtr[i*4+1] = nq.1
            newQuatPtr[i*4+2] = nq.2; newQuatPtr[i*4+3] = nq.3
            newSVPtr[i*3+0] = nsv.0;  newSVPtr[i*3+1] = nsv.1; newSVPtr[i*3+2] = nsv.2
        }

        return Gaussians3D(
            meanVectors: newMeans, singularValues: newSVs, quaternions: newQuats,
            colors: gaussians.colors, opacities: gaussians.opacities
        )
    }

    /// 対称 3×3 行列をヤコビ法で固有値分解し、(quaternion, singular_values) を返す。
    /// 完全スタック演算（ヒープアロケーション 0 回）により数百万点の反復でもメモリ肥大化ゼロを実現。
    private func symmetricEigenDecomposition3x3(
        _ cp00: Double, _ cp01: Double, _ cp02: Double,
        _ cp11: Double, _ cp12: Double,
        _ cp22: Double
    ) -> (quat: (Float, Float, Float, Float), sv: (Float, Float, Float)) {
        var a00 = cp00, a01 = cp01, a02 = cp02
        var a11 = cp11, a12 = cp12
        var a22 = cp22

        var v00 = 1.0, v01 = 0.0, v02 = 0.0
        var v10 = 0.0, v11 = 1.0, v12 = 0.0
        var v20 = 0.0, v21 = 0.0, v22 = 1.0

        for _ in 0..<50 {
            let val01 = abs(a01), val02 = abs(a02), val12 = abs(a12)
            var maxVal = val01; var p = 0, q = 1
            if val02 > maxVal { maxVal = val02; p = 0; q = 2 }
            if val12 > maxVal { maxVal = val12; p = 1; q = 2 }

            if maxVal < 1e-12 { break }

            let app = (p == 0) ? a00 : a11
            let aqq = (q == 1) ? a11 : a22
            let apq = (p == 0 && q == 1) ? a01 : ((p == 0 && q == 2) ? a02 : a12)

            let theta = (aqq - app) / (2.0 * apq)
            let t = theta >= 0 ? 1.0 / (theta + sqrt(1.0 + theta * theta)) : 1.0 / (theta - sqrt(1.0 + theta * theta))
            let c = 1.0 / sqrt(1.0 + t * t), s = t * c

            let newApp = c*c*app - 2.0*s*c*apq + s*s*aqq
            let newAqq = s*s*app + 2.0*s*c*apq + c*c*aqq

            if p == 0 && q == 1 {
                a00 = newApp; a11 = newAqq; a01 = 0
                let a02Old = a02, a12Old = a12
                a02 = c * a02Old - s * a12Old
                a12 = s * a02Old + c * a12Old
            } else if p == 0 && q == 2 {
                a00 = newApp; a22 = newAqq; a02 = 0
                let a01Old = a01, a12Old = a12
                a01 = c * a01Old - s * a12Old
                a12 = s * a01Old + c * a12Old
            } else { // p == 1, q == 2
                a11 = newApp; a22 = newAqq; a12 = 0
                let a01Old = a01, a02Old = a02
                a01 = c * a01Old - s * a02Old
                a02 = s * a01Old + c * a02Old
            }

            // 固有ベクトル v (3x3) の更新: v' = v * R(p,q,theta)
            // 列 p と列 q の回転: v_{r,p}' = c * v_{r,p} - s * v_{r,q}, v_{r,q}' = s * v_{r,p} + c * v_{r,q}
            if p == 0 && q == 1 {
                let t00 = v00, t01 = v01; v00 = c * t00 - s * t01; v01 = s * t00 + c * t01
                let t10 = v10, t11 = v11; v10 = c * t10 - s * t11; v11 = s * t10 + c * t11
                let t20 = v20, t21 = v21; v20 = c * t20 - s * t21; v21 = s * t20 + c * t21
            } else if p == 0 && q == 2 {
                let t00 = v00, t02 = v02; v00 = c * t00 - s * t02; v02 = s * t00 + c * t02
                let t10 = v10, t12 = v12; v10 = c * t10 - s * t12; v12 = s * t10 + c * t12
                let t20 = v20, t22 = v22; v20 = c * t20 - s * t22; v22 = s * t20 + c * t22
            } else { // p == 1, q == 2
                let t01 = v01, t02 = v02; v01 = c * t01 - s * t02; v02 = s * t01 + c * t02
                let t11 = v11, t12 = v12; v11 = c * t11 - s * t12; v12 = s * t11 + c * t12
                let t21 = v21, t22 = v22; v21 = c * t21 - s * t22; v22 = s * t21 + c * t22
            }
        }

        let ev0 = max(0.0, a00), ev1 = max(0.0, a11), ev2 = max(0.0, a22)
        // 固有値を降順ソート
        var i0 = 0, i1 = 1, i2 = 2
        var val0 = ev0, val1 = ev1, val2 = ev2
        if val1 > val0 {
            swap(&val0, &val1); swap(&i0, &i1)
        }
        if val2 > val0 {
            let tmpVal = val2; let tmpIdx = i2
            val2 = val1; i2 = i1
            val1 = val0; i1 = i0
            val0 = tmpVal; i0 = tmpIdx
        } else if val2 > val1 {
            swap(&val1, &val2); swap(&i1, &i2)
        }

        func getV(_ r: Int, _ c: Int) -> Double {
            if r == 0 { return c == 0 ? v00 : (c == 1 ? v01 : v02) }
            if r == 1 { return c == 0 ? v10 : (c == 1 ? v11 : v12) }
            return c == 0 ? v20 : (c == 1 ? v21 : v22)
        }

        var r00 = getV(0, i0), r01 = getV(0, i1), r02 = getV(0, i2)
        var r10 = getV(1, i0), r11 = getV(1, i1), r12 = getV(1, i2)
        var r20 = getV(2, i0), r21 = getV(2, i1), r22 = getV(2, i2)

        let det = r00*(r11*r22 - r12*r21) - r01*(r10*r22 - r12*r20) + r02*(r10*r21 - r11*r20)
        if det < 0 {
            r02 = -r02; r12 = -r12; r22 = -r22
        }

        let trace = r00 + r11 + r22
        var qw, qx, qy, qz: Double
        if trace > 0 {
            let s = 0.5 / sqrt(trace + 1.0)
            qw = 0.25 / s
            qx = (r21 - r12) * s
            qy = (r02 - r20) * s
            qz = (r10 - r01) * s
        } else if r00 > r11 && r00 > r22 {
            let s = 2.0 * sqrt(1.0 + r00 - r11 - r22)
            qw = (r21 - r12) / s
            qx = 0.25 * s
            qy = (r01 + r10) / s
            qz = (r02 + r20) / s
        } else if r11 > r22 {
            let s = 2.0 * sqrt(1.0 + r11 - r00 - r22)
            qw = (r02 - r20) / s
            qx = (r01 + r10) / s
            qy = 0.25 * s
            qz = (r12 + r21) / s
        } else {
            let s = 2.0 * sqrt(1.0 + r22 - r00 - r11)
            qw = (r10 - r01) / s
            qx = (r02 + r20) / s
            qy = (r12 + r21) / s
            qz = 0.25 * s
        }
        let norm = sqrt(qw*qw + qx*qx + qy*qy + qz*qz)
        if norm > 1e-12 { qw /= norm; qx /= norm; qy /= norm; qz /= norm }

        return (
            quat: (Float(qw), Float(qx), Float(qy), Float(qz)),
            sv:   (Float(sqrt(val0)), Float(sqrt(val1)), Float(sqrt(val2)))
        )
    }

    // MARK: - PLY Export

    /// Python の save_ply() と同一フォーマットで PLY を書き出す。
    /// 事前サイズ計算＆直接メモリバッファ書き込みにより realloc と断片化をゼロにして高速保存。
    private func savePLY(
        gaussians: Gaussians3D,
        focalLengthPx: Float,
        originalWidth: Int,
        originalHeight: Int,
        to url: URL,
        decimation: Float,
        blackPoint: Double = 0.0
    ) throws {
        let mPtr = gaussians.meanVectors.dataPointer.assumingMemoryBound(to: Float.self)
        let sPtr = gaussians.singularValues.dataPointer.assumingMemoryBound(to: Float.self)
        let qPtr = gaussians.quaternions.dataPointer.assumingMemoryBound(to: Float.self)
        let cPtr = gaussians.colors.dataPointer.assumingMemoryBound(to: Float.self)
        let oPtr = gaussians.opacities.dataPointer.assumingMemoryBound(to: Float.self)

        // 有効インデックスを選別（極端に透明 or 黒い点を除外）
        var validIndices = [Int]()
        validIndices.reserveCapacity(gaussians.count)
        for i in 0..<gaussians.count {
            if oPtr[i] > 0.01 && (cPtr[i*3]+cPtr[i*3+1]+cPtr[i*3+2]) > 0.01 {
                validIndices.append(i)
            }
        }

        // 間引き
        let keepIndices: [Int]
        if decimation < 1.0 {
            let keepCount = max(1, Int(Float(validIndices.count) * decimation))
            // 重要度（scale×opacity）でソートして上位を保持
            let scores = validIndices.map { i -> (Int, Float) in
                let vol = sPtr[i*3]*sPtr[i*3+1]*sPtr[i*3+2]
                return (i, vol * oPtr[i])
            }.sorted { $0.1 > $1.1 }.prefix(keepCount).map { $0.0 }.sorted()
            keepIndices = scores
        } else {
            keepIndices = validIndices
        }

        // disparity 分位数（深度範囲）
        let disparities = keepIndices.compactMap { i -> Float? in
            let z = mPtr[i*3+2]; return z > 1e-6 ? 1.0/z : nil
        }.sorted()
        let q10 = disparities.isEmpty ? 0.0 : disparities[max(0, Int(Float(disparities.count)*0.1))]
        let q90 = disparities.isEmpty ? 1.0 : disparities[min(disparities.count-1, Int(Float(disparities.count)*0.9))]

        // PLY 高速一括書き出し
        let headerStr = """
ply
format binary_little_endian 1.0
element vertex \(keepIndices.count)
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
end_header\n
"""
        guard let headerData = headerStr.data(using: .ascii) else {
            throw SHARPError.contextCreationFailed
        }

        let vertexStride = 56 // 14 floats * 4 bytes
        let footerSize = 128
        let totalSize = headerData.count + keepIndices.count * vertexStride + footerSize
        var d = Data(count: totalSize)

        d.withUnsafeMutableBytes { (rawBuf: UnsafeMutableRawBufferPointer) in
            var offset = 0
            let base = rawBuf.baseAddress!

            // ヘッダーを一括コピー
            headerData.withUnsafeBytes { hBuf in
                base.copyMemory(from: hBuf.baseAddress!, byteCount: headerData.count)
            }
            offset += headerData.count

            // 頂点データ
            func linearToSRGB(_ v: Float) -> Float {
                return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0/2.4) - 0.055
            }
            let shCoeff = sqrt(1.0 / (4.0 * Float.pi))

            let hasBlackPointShift = (blackPoint != 0.0)
            let bpBias = Float(-blackPoint)
            let bpScale = max(Float(1.0 + blackPoint), 1e-6)
            func restoreLinearChannel(_ c: Float) -> Float {
                guard hasBlackPointShift else { return min(max(c, 0.0), 1.0) }
                return min(max((c - bpBias) / bpScale, 0.0), 1.0)
            }

            var curVertex = base.advanced(by: offset)
            for i in keepIndices {
                // 色: ブラックポイント逆変換 (linearRGB) → sRGB → 球面調和係数
                let rLin = restoreLinearChannel(cPtr[i*3 + 0])
                let gLin = restoreLinearChannel(cPtr[i*3 + 1])
                let bLin = restoreLinearChannel(cPtr[i*3 + 2])

                // 不透明度: inverse sigmoid
                let alp = min(max(oPtr[i], 1e-6), 1.0 - 1e-6)

                var record: (
                    Float, Float, Float,
                    Float, Float, Float,
                    Float,
                    Float, Float, Float,
                    Float, Float, Float, Float
                ) = (
                    mPtr[i*3 + 0], mPtr[i*3 + 1], mPtr[i*3 + 2],
                    (linearToSRGB(rLin) - 0.5) / shCoeff,
                    (linearToSRGB(gLin) - 0.5) / shCoeff,
                    (linearToSRGB(bLin) - 0.5) / shCoeff,
                    log(alp / (1.0 - alp)),
                    log(max(sPtr[i*3 + 0], 1e-10)),
                    log(max(sPtr[i*3 + 1], 1e-10)),
                    log(max(sPtr[i*3 + 2], 1e-10)),
                    qPtr[i*4 + 0], qPtr[i*4 + 1], qPtr[i*4 + 2], qPtr[i*4 + 3]
                )
                withUnsafeBytes(of: &record) { recBuf in
                    curVertex.copyMemory(from: recBuf.baseAddress!, byteCount: vertexStride)
                }
                curVertex = curVertex.advanced(by: vertexStride)
            }
            offset += keepIndices.count * vertexStride

            // フッター書き込み
            var curFooter = base.advanced(by: offset)

            // Extrinsic（4×4 単位行列, 16 floats = 64 bytes）
            let extrinsic: [Float] = [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]
            extrinsic.withUnsafeBytes { eBuf in
                curFooter.copyMemory(from: eBuf.baseAddress!, byteCount: 64)
            }
            curFooter = curFooter.advanced(by: 64)

            // Intrinsic（3×3、元画像サイズ基準, 9 floats = 36 bytes）
            let W = Float(originalWidth), H = Float(originalHeight)
            let intrinsic: [Float] = [
                focalLengthPx, 0, W * 0.5,
                0, focalLengthPx, H * 0.5,
                0, 0, 1
            ]
            intrinsic.withUnsafeBytes { iBuf in
                curFooter.copyMemory(from: iBuf.baseAddress!, byteCount: 36)
            }
            curFooter = curFooter.advanced(by: 36)

            // Image size（元画像の幅・高さ, 2 uint32 = 8 bytes）
            var imgW = UInt32(originalWidth)
            var imgH = UInt32(originalHeight)
            withUnsafeBytes(of: &imgW) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 4) }
            curFooter = curFooter.advanced(by: 4)
            withUnsafeBytes(of: &imgH) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 4) }
            curFooter = curFooter.advanced(by: 4)

            // Frame（フレーム数, ガウス数, 2 int32 = 8 bytes）
            var frame1: Int32 = 1
            var frame2: Int32 = Int32(keepIndices.count)
            withUnsafeBytes(of: &frame1) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 4) }
            curFooter = curFooter.advanced(by: 4)
            withUnsafeBytes(of: &frame2) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 4) }
            curFooter = curFooter.advanced(by: 4)

            // Disparity（深度範囲の分位数, 2 floats = 8 bytes）
            var disp1 = Float(q10)
            var disp2 = Float(q90)
            withUnsafeBytes(of: &disp1) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 4) }
            curFooter = curFooter.advanced(by: 4)
            withUnsafeBytes(of: &disp2) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 4) }
            curFooter = curFooter.advanced(by: 4)

            // Color space（sRGB = 1, 1 byte）
            var csVal: UInt8 = 1
            withUnsafeBytes(of: &csVal) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 1) }
            curFooter = curFooter.advanced(by: 1)

            // Version（1.7.0, 3 bytes）
            var v1: UInt8 = 1, v2: UInt8 = 7, v3: UInt8 = 0
            withUnsafeBytes(of: &v1) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 1) }
            curFooter = curFooter.advanced(by: 1)
            withUnsafeBytes(of: &v2) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 1) }
            curFooter = curFooter.advanced(by: 1)
            withUnsafeBytes(of: &v3) { curFooter.copyMemory(from: $0.baseAddress!, byteCount: 1) }
        }

        try d.write(to: url)
    }

    // MARK: - Error Types

    enum SHARPError: Error {
        case imageLoadFailed
        case imageResizeFailed
        case contextCreationFailed
        case outputExtractionFailed
    }
}

// MARK: - Gaussians3D

struct Gaussians3D {
    let meanVectors: MLMultiArray
    let singularValues: MLMultiArray
    let quaternions: MLMultiArray
    let colors: MLMultiArray
    let opacities: MLMultiArray
    var count: Int { return meanVectors.shape[1].intValue }
}
