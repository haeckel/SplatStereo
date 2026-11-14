import Foundation
import CoreGraphics
import CoreML
import StereoStudioCore

/// DDColor Tiny (ICCV 2023, Apache-2.0) の Core ML 版による学習ベースのモノクロ写真カラー化。
///
/// - 入力: 512×512 RGB [0,1]（グレースケールを3ch複製）
/// - 出力: 512×512 の Lab 色空間 a/b チャンネル
///
/// 元画像の L（明度）はそのまま保持し、推定した a/b のみを元解像度へ拡大して合成するため、
/// ピントやディテールは無劣化のまま「意味（髪・肌・金属・壁など）を理解した」着色ができる。
final class DDColorRunner: @unchecked Sendable {
    static let shared = DDColorRunner()
    
    static let inputSize = 512
    
    private let lock = NSLock()
    private var model: MLModel?
    
    private static let remoteBase = "https://huggingface.co/mlboydaisuke/DDColor-Tiny-CoreML/resolve/main/DDColor_Tiny.mlpackage"
    
    static var modelsDir: URL {
        let fm = FileManager.default
        for root in StudioModelLocator.existingModelRoots(preferredAppFolder: "SplatStereo", subpath: "Models") {
            let compiled = root.url.appendingPathComponent("DDColor_Tiny.mlmodelc", isDirectory: true)
            let pkg = root.url.appendingPathComponent("DDColor_Tiny.mlpackage", isDirectory: true)
            if fm.fileExists(atPath: compiled.path) || fm.fileExists(atPath: pkg.path) {
                return root.url
            }
        }
        return StudioModelLocator.preferredStorageDirectory(appFolder: "SplatStereo", subpath: "Models", createIfMissing: false)
    }
    
    static var packageURL: URL { modelsDir.appendingPathComponent("DDColor_Tiny.mlpackage", isDirectory: true) }
    static var compiledURL: URL { modelsDir.appendingPathComponent("DDColor_Tiny.mlmodelc", isDirectory: true) }
    
    private static var weightURL: URL {
        packageURL.appendingPathComponent("Data/com.apple.CoreML/weights/weight.bin")
    }
    
    /// モデルがローカルに存在するか（ダウンロード済みか）
    static var isModelAvailable: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: compiledURL.path) || fm.fileExists(atPath: weightURL.path)
    }
    
    // MARK: - Model Loading
    
    /// モデルをロード（未取得なら Hugging Face から自動ダウンロード → コンパイル → キャッシュ）。
    /// 取得・ロードに失敗した場合は nil を返し、呼び出し側はルールベース着色にフォールバックする。
    func loadModel(progressHandler: (@Sendable (String) -> Void)? = nil) async -> MLModel? {
        if let m = cachedModel() { return m }
        
        let fm = FileManager.default
        let config = MLModelConfiguration()
        config.computeUnits = .all  // 変換時に検証された設定
        
        // 1. コンパイル済みキャッシュ
        if fm.fileExists(atPath: Self.compiledURL.path) {
            if let m = try? MLModel(contentsOf: Self.compiledURL, configuration: config) {
                store(m)
                return m
            }
            try? fm.removeItem(at: Self.compiledURL)
        }
        
        // 2. mlpackage が無ければダウンロード
        if !fm.fileExists(atPath: Self.weightURL.path) {
            progressHandler?("カラー化AIモデル (DDColor) をダウンロード中...")
            guard await downloadPackage() else { return nil }
        }
        
        // 3. コンパイルしてキャッシュ
        do {
            progressHandler?("カラー化AIモデルを準備中...")
            let tmp = try await MLModel.compileModel(at: Self.packageURL)
            if fm.fileExists(atPath: Self.compiledURL.path) {
                try? fm.removeItem(at: Self.compiledURL)
            }
            let finalURL = (try? fm.moveItem(at: tmp, to: Self.compiledURL)) != nil ? Self.compiledURL : tmp
            let m = try MLModel(contentsOf: finalURL, configuration: config)
            store(m)
            return m
        } catch {
            print("[DDColorRunner] Model compile/load failed: \(error.localizedDescription)")
            return nil
        }
    }
    
    private func store(_ m: MLModel) {
        lock.withLock { model = m }
    }
    
    /// カラー化モデルを解放する
    func releaseModel() {
        autoreleasepool {
            lock.withLock { model = nil }
        }
    }
    
    private func cachedModel() -> MLModel? {
        lock.withLock { model }
    }
    
    private func downloadPackage() async -> Bool {
        let fm = FileManager.default
        let pkg = Self.packageURL
        do {
            try fm.createDirectory(at: pkg.appendingPathComponent("Data/com.apple.CoreML/weights", isDirectory: true),
                                   withIntermediateDirectories: true)
            let files = [
                "Manifest.json",
                "Data/com.apple.CoreML/model.mlmodel",
                "Data/com.apple.CoreML/weights/weight.bin"
            ]
            for rel in files {
                guard let url = URL(string: "\(Self.remoteBase)/\(rel)") else { return false }
                let (tmpURL, response) = try await URLSession.shared.download(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    print("[DDColorRunner] Download failed: \(rel)")
                    return false
                }
                let local = pkg.appendingPathComponent(rel)
                if fm.fileExists(atPath: local.path) { try? fm.removeItem(at: local) }
                try fm.moveItem(at: tmpURL, to: local)
            }
            return fm.fileExists(atPath: Self.weightURL.path)
        } catch {
            print("[DDColorRunner] Download error: \(error.localizedDescription)")
            try? fm.removeItem(at: pkg)
            return false
        }
    }
    
    // MARK: - Inference
    
    /// 元画像の RGBA（premultipliedLast, 8bit）から、元解像度の Lab a/b マップを推定する。
    /// - Returns: (a, b) それぞれ width*height 要素（Lab 単位、概ね -128...127）
    static func predictAB(
        model: MLModel,
        rgba: [UInt8],
        width: Int,
        height: Int
    ) throws -> (a: [Float], b: [Float]) {
        let S = inputSize
        
        // 1. 元画像の明度 → グレー値 [0,1]（sRGB）
        var gray = [Float](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let o = i * 4
            let y = 0.299 * Float(rgba[o]) + 0.587 * Float(rgba[o + 1]) + 0.114 * Float(rgba[o + 2])
            gray[i] = y / 255.0
        }
        
        // 2. 512×512 へ面積平均で縮小（エイリアス防止）
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: S), NSNumber(value: S)], dataType: .float32)
        let ptr = input.dataPointer.assumingMemoryBound(to: Float.self)
        let plane = S * S
        let sx = Float(width) / Float(S)
        let sy = Float(height) / Float(S)
        for ty in 0..<S {
            let y0 = Int(Float(ty) * sy)
            let y1 = max(y0 + 1, min(height, Int(Float(ty + 1) * sy)))
            for tx in 0..<S {
                let x0 = Int(Float(tx) * sx)
                let x1 = max(x0 + 1, min(width, Int(Float(tx + 1) * sx)))
                var sum: Float = 0
                var cnt: Float = 0
                for yy in y0..<min(y1, height) {
                    let row = yy * width
                    for xx in x0..<min(x1, width) {
                        sum += gray[row + xx]
                        cnt += 1
                    }
                }
                let v = cnt > 0 ? sum / cnt : 0
                let idx = ty * S + tx
                ptr[idx] = v
                ptr[plane + idx] = v
                ptr[2 * plane + idx] = v
            }
        }
        
        // 3. 推論
        let provider = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: input)])
        let out = try model.prediction(from: provider)
        guard let ab = out.featureValue(for: "ab_channels")?.multiArrayValue else {
            throw SHARPModelRunner.SHARPError.contextCreationFailed
        }
        
        // 出力を Float 配列へ（float16/float32 両対応、ストライド考慮）
        let strides = ab.strides.map { $0.intValue }
        let cStride = strides[1], yStride = strides[2], xStride = strides[3]
        var abA = [Float](repeating: 0, count: plane)
        var abB = [Float](repeating: 0, count: plane)
        switch ab.dataType {
        case .float32:
            let p = ab.dataPointer.assumingMemoryBound(to: Float.self)
            for y in 0..<S { for x in 0..<S {
                let base = y * yStride + x * xStride
                abA[y * S + x] = p[base]
                abB[y * S + x] = p[base + cStride]
            } }
        default:
            for y in 0..<S { for x in 0..<S {
                abA[y * S + x] = ab[[0, 0, NSNumber(value: y), NSNumber(value: x)]].floatValue
                abB[y * S + x] = ab[[0, 1, NSNumber(value: y), NSNumber(value: x)]].floatValue
            } }
        }
        
        // 4. 元解像度へバイリニア拡大（色は低周波なので十分）
        var outA = [Float](repeating: 0, count: width * height)
        var outB = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let fy = max(0, min(Float(S - 1), (Float(y) + 0.5) * Float(S) / Float(height) - 0.5))
            let iy = Int(fy); let iy1 = min(iy + 1, S - 1); let wy = fy - Float(iy)
            for x in 0..<width {
                let fx = max(0, min(Float(S - 1), (Float(x) + 0.5) * Float(S) / Float(width) - 0.5))
                let ix = Int(fx); let ix1 = min(ix + 1, S - 1); let wx = fx - Float(ix)
                let i00 = iy * S + ix, i01 = iy * S + ix1, i10 = iy1 * S + ix, i11 = iy1 * S + ix1
                let w00 = (1 - wx) * (1 - wy), w01 = wx * (1 - wy), w10 = (1 - wx) * wy, w11 = wx * wy
                outA[y * width + x] = abA[i00] * w00 + abA[i01] * w01 + abA[i10] * w10 + abA[i11] * w11
                outB[y * width + x] = abB[i00] * w00 + abB[i01] * w01 + abB[i10] * w10 + abB[i11] * w11
            }
        }
        return (outA, outB)
    }
    
    // MARK: - Color Space Helpers (sRGB D65)
    
    @inline(__always) static func srgbToLinear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }
    @inline(__always) static func linearToSrgb(_ c: Float) -> Float {
        let v = max(0, min(1, c))
        return v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1.0 / 2.4) - 0.055
    }
    
    /// グレー値 v（sRGB [0,1]）と a/b から sRGB [0,1] を復元
    @inline(__always) static func labToSRGB(L: Float, a: Float, b: Float) -> (Float, Float, Float) {
        let fy = (L + 16) / 116
        let fx = fy + a / 500
        let fz = fy - b / 200
        func finv(_ t: Float) -> Float {
            let t3 = t * t * t
            return t3 > 0.008856 ? t3 : (t - 16.0 / 116.0) / 7.787
        }
        let X = 0.95047 * finv(fx)
        let Y = 1.00000 * finv(fy)
        let Z = 1.08883 * finv(fz)
        let r =  3.2404542 * X - 1.5371385 * Y - 0.4985314 * Z
        let g = -0.9692660 * X + 1.8760108 * Y + 0.0415560 * Z
        let bl = 0.0556434 * X - 0.2040259 * Y + 1.0572252 * Z
        return (linearToSrgb(r), linearToSrgb(g), linearToSrgb(bl))
    }
    
    /// sRGB グレー値 v [0,1] → Lab の L
    @inline(__always) static func grayToL(_ v: Float) -> Float {
        let Y = srgbToLinear(v)
        let f = Y > 0.008856 ? cbrtf(Y) : (7.787 * Y + 16.0 / 116.0)
        return 116 * f - 16
    }
}
