import Foundation
import StereoStudioCore
import Metal
import MetalKit
import os
import simd
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

public struct MetalBoundingBox: Sendable {
    public var minPoint: SIMD3<Float>
    public var maxPoint: SIMD3<Float>

    public init(minPoint: SIMD3<Float> = SIMD3<Float>(repeating: .infinity), maxPoint: SIMD3<Float> = SIMD3<Float>(repeating: -.infinity)) {
        self.minPoint = minPoint
        self.maxPoint = maxPoint
    }

    public mutating func expand(by point: SIMD3<Float>) {
        minPoint = simd_min(minPoint, point)
        maxPoint = simd_max(maxPoint, point)
    }

    public func clamp(_ point: SIMD3<Float>) -> SIMD3<Float> {
        return simd_clamp(point, minPoint, maxPoint)
    }

    public func applying(_ matrix: matrix_float4x4) -> MetalBoundingBox {
        let corners: [SIMD3<Float>] = [
            SIMD3<Float>(minPoint.x, minPoint.y, minPoint.z),
            SIMD3<Float>(maxPoint.x, minPoint.y, minPoint.z),
            SIMD3<Float>(minPoint.x, maxPoint.y, minPoint.z),
            SIMD3<Float>(maxPoint.x, maxPoint.y, minPoint.z),
            SIMD3<Float>(minPoint.x, minPoint.y, maxPoint.z),
            SIMD3<Float>(maxPoint.x, minPoint.y, maxPoint.z),
            SIMD3<Float>(minPoint.x, maxPoint.y, maxPoint.z),
            SIMD3<Float>(maxPoint.x, maxPoint.y, maxPoint.z)
        ]
        var newBox = MetalBoundingBox()
        for c in corners {
            let p4 = matrix * SIMD4<Float>(c.x, c.y, c.z, 1.0)
            newBox.expand(by: SIMD3<Float>(p4.x, p4.y, p4.z))
        }
        return newBox
    }
}

@MainActor
public class MetalSceneRenderer: NSObject, MTKViewDelegate {
    private static let log =
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "SplatStereo",
               category: "MetalSceneRenderer")

    enum RendererError: Error {
        case anaglyphShaderNotFound
    }

    public let metalKitView: MTKView
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue

    public var model: URL?
    public var splatRenderer: SplatRenderer?
    public private(set) var modelBoundingBox: MetalBoundingBox? = nil

    private let inFlightSemaphore = DispatchSemaphore(value: MetalSceneConstants.maxSimultaneousRenders)

    public var lastRotationUpdateTimestamp: Date? = nil
    public var autoRotateEnabled = false
    public var yaw: Angle = .zero
    public var pitch: Angle = .zero
    public var distance: Float = -MetalSceneConstants.modelCenterZ
    public var fovy: Angle = MetalSceneConstants.fovy
    public var panX: Float = 0
    public var panY: Float = 0

    // External camera tracking (synchronized from Three.js / animation engine)
    public var customCameraPosition: SIMD3<Float>? = SIMD3<Float>(0, 0, -3.0)
    public var customCameraTarget: SIMD3<Float>? = SIMD3<Float>(0, 0, 0)
    public var customCameraUp: SIMD3<Float>? = SIMD3<Float>(0, -1, 0)

    // Model transforms (from SplatStereo settings)
    public var modelOffsetX: Float = 0
    public var modelOffsetY: Float = 0
    public var modelOffsetZ: Float = 0
    public var modelScale: Float = 1.0
    public var swingPivot: Float = 0.0

    // Background color settings (Solid or Gradient)
    public var backgroundColor: String = "#000000FF"
    public var backgroundColorBottom: String = "#333333FF"
    public var bgMode: Int = 0

    private var backgroundParams: BackgroundParams {
        BackgroundParams(
            topColor: parseColorHex(backgroundColor),
            bottomColor: parseColorHex(backgroundColorBottom),
            bgMode: UInt32(bgMode)
        )
    }

    // Real-time lighting settings
    public var lightingEnabled: Bool = false
    public var lightAzimuth: Double = 45.0
    public var lightElevation: Double = 50.0
    public var lightIntensity: Double = 2.10
    public var ambientIntensity: Double = 2.20
    public var shadowContrast: Double = 2.0

    private var lightingParameters: SplatRenderer.LightingParameters {
        let phi = (90.0 - lightElevation) * .pi / 180.0
        let theta = lightAzimuth * .pi / 180.0
        let x = Float(sin(phi) * sin(theta))
        let y = Float(cos(phi))
        let z = Float(sin(phi) * cos(theta))
        let len = sqrt(x*x + y*y + z*z)
        let worldDir = len > 0.0001 ? SIMD3<Float>(x/len, y/len, z/len) : SIMD3<Float>(0, 1, 0)

        return SplatRenderer.LightingParameters(
            enabled: lightingEnabled,
            lightDirection: worldDir,
            lightIntensity: Float(lightIntensity),
            ambientIntensity: Float(ambientIntensity),
            shadowContrast: Float(shadowContrast)
        )
    }

    // Native bookmark animation
    var bookmarks: [Bookmark] = []
    public var selectedBookmarkId: UUID? = nil
    public var isLoopSequence: Bool = true
    public var didFinishPlaybackNaturally: Bool = false
    public var onPlaybackFinished: (() -> Void)? = nil
    public var isPlaying: Bool = false {
        didSet {
            if isPlaying != oldValue {
                lastFrameTimestamp = nil
                metalKitView.isPaused = !isPlaying
                metalKitView.enableSetNeedsDisplay = !isPlaying
                if isPlaying {
                    didFinishPlaybackNaturally = false
                    currentPlaybackTime = computePlaybackStartOffset()
                    applyCurrentFrame()
                    metalKitView.needsDisplay = true
                } else {
                    currentPlaybackTime = computePlaybackStartOffset()
                    if !didFinishPlaybackNaturally {
                        resetToSelectedOrFirstKeyframe()
                    }
                    metalKitView.needsDisplay = true
                }
            }
        }
    }
    public var playbackSpeed: Double = 1.0
    public var currentPlaybackTime: Double = 0.0
    private var lastFrameTimestamp: Date? = nil
    public var isExportingVideo: Bool = false

    /// Playback adaptive subsampling step (1 = 100% full quality, 2 = 50% splats during playback)
    public var playbackSplatStep: UInt32 {
        guard isPlaying else { return 1 }
        let count = splatRenderer?.splatCount ?? 0
        if count > 3_000_000 {
            return 2
        }
        return 1
    }

    public func computePlaybackStartOffset() -> Double {
        guard let selId = selectedBookmarkId else { return 0.0 }
        var offset = 0.0
        for b in bookmarks {
            if b.id == selId {
                return offset
            }
            offset += max(0.0, b.waitTime) + max(0.001, b.duration)
        }
        return 0.0
    }

    public func applyCurrentFrame() {
        guard !bookmarks.isEmpty else { return }
        let state = BookmarkAnimationEngine.evaluate(
            at: currentPlaybackTime,
            bookmarks: bookmarks,
            isLoop: isLoopSequence
        )
        customCameraPosition = state.position
        customCameraTarget = state.target
        customCameraUp = state.up
        fovy = Angle(degrees: Double(state.fov))
        focus = state.focus
        depth = state.depth
        brightness = state.brightness
        contrast = state.contrast
        restoreBlackPoint = state.restoreBlackPoint
        lightingEnabled = state.lightingEnabled
        lightAzimuth = state.lightAzimuth
        lightElevation = state.lightElevation
        lightIntensity = state.lightIntensity
        ambientIntensity = state.ambientIntensity
        shadowContrast = state.shadowContrast
        modelOffsetX = state.modelOffsetX
        modelOffsetY = state.modelOffsetY
        modelOffsetZ = state.modelOffsetZ
        modelScale = state.modelScale
    }

    public func resetToSelectedOrFirstKeyframe() {
        if let selId = selectedBookmarkId, let selected = bookmarks.first(where: { $0.id == selId }) {
            applyBookmark(selected)
        } else if let first = bookmarks.first {
            applyBookmark(first)
        } else if !bookmarks.isEmpty {
            let state = BookmarkAnimationEngine.evaluate(
                at: 0.0,
                bookmarks: bookmarks,
                isLoop: true
            )
            customCameraPosition = state.position
            customCameraTarget = state.target
            customCameraUp = state.up
            fovy = Angle(degrees: Double(state.fov))
            focus = state.focus
            depth = state.depth
            brightness = state.brightness
            contrast = state.contrast
            restoreBlackPoint = state.restoreBlackPoint
            lightingEnabled = state.lightingEnabled
            lightAzimuth = state.lightAzimuth
            lightElevation = state.lightElevation
            lightIntensity = state.lightIntensity
            ambientIntensity = state.ambientIntensity
            shadowContrast = state.shadowContrast
            modelOffsetX = state.modelOffsetX
            modelOffsetY = state.modelOffsetY
            modelOffsetZ = state.modelOffsetZ
            modelScale = state.modelScale
            modelOffsetX = state.modelOffsetX
            modelOffsetY = state.modelOffsetY
            modelOffsetZ = state.modelOffsetZ
            modelScale = state.modelScale
            metalKitView.needsDisplay = true
        }
    }

    // SplatStereo stereoscopic controls (synchronized with WebGL Three.js StereoCamera2)
    public var baseFocus: Float = 0.0
    /// ステレオウインドウ (-300.0 ~ 300.0)
    public var focus: Float = 0.0
    
    /// シーンの初期化（構図最適化・自動ステレオウィンドウ調整・初回GPUソート）が完了し、美しい完成映像が描画可能かどうか
    public var isSceneReadyToDisplay: Bool = false
    
    /// レンダリングおよび投影計算に実際に使われる実効フォーカス（旧バージョンと100%完全同一の絶対フォーカス値）
    public var effectiveFocus: Float {
        focus
    }
    public var depth: Float = 12.0    // ステレオベース (0.0 ~ 200.0)
    public var roll: Float = 0.0      // カメラロール角 (度数法)
    /// Swaps which eye's image is used for left/right half or channel.
    public var swapEyes: Bool = false
    public var isHalfSBS: Bool = false
    public var displayMode: MetalDisplayMode = .sbs
    public var stereoBorderSize: Float = 2.0
    public var stereoBorderColor: String = "#000000FF"

    // Dynamic Floating Window (DFW) to prevent window violations
    public var dfwMode: Int = 1        // 0: Off, 1: Dynamic (Auto), 2: Fixed
    public var dfwAmount: Float = 0.03 // 0.01 ~ 0.08
    public var dfwSoftness: Float = 0.5
    /// 飛び出し比率 (前駆・後背空間比率: -0.25 ~ 1.75, デフォルト 0.0 = 手前0%/奥100%, +1.75 = 手前175%, -0.25 = 奥引き込み25%)
    public var popOutRatio: Float = 0.0

    // MARK: - 案件4: 物理シネマ・リグ (Cinema Rig Mode) プロパティ
    public var isCinemaRigMode: Bool = false
    public var rigInteraxial: Float = 64.0             // mm (基線長: 1.0〜300.0)
    public var rigConvergenceDistance: Float = 2.0      // m (ゼロ視差面距離: 0.2〜20.0)
    /// 幾何学的に厳密算出された現在のゼロ視差面距離 [m]
    public var currentZeroParallaxDistance: Float = 2.0

    private var dfwParams: DFWParams {
        if dfwMode == 0 {
            return DFWParams(maskWidth: 0, softness: 0, enabled: 0)
        }
        let width: Float
        if dfwMode == 1 {
            // Dynamic モード: 前駆視差（飛び出し）量に連動してマスク幅を動的スケーリング
            let popOutAmount = max(0.0, effectiveFocus + 60.0 + (depth - 30.0) * 2.0)
            let dynamicScale = min(1.6, max(0.2, popOutAmount / 75.0))
            width = dfwAmount * Float(dynamicScale)
        } else {
            // Fixed モード: 常時固定幅
            width = dfwAmount
        }
        return DFWParams(maskWidth: width, softness: dfwSoftness, enabled: 1)
    }

    // SplatStereo color grading controls (synchronized with WebGL)
    public var brightness: Float = 0.0
    public var contrast: Float = 0.0
    public var restoreBlackPoint: Float = 0.0

    // Polarized / Interlaced physical screen scanline synchronization
    public var screenYOffset: UInt32 = 0

    // FPS tracking
    public var onFPSUpdate: ((Int) -> Void)?
    private var fpsFrameCount: Int = 0
    private var lastFPSComputeTime: Date = Date()

    public var drawableSize: CGSize = .zero

    // Offscreen render targets for anaglyph & LR/RL & interlaced
    private var offscreenTextureSize: CGSize = .zero
    private var leftEyeColorTexture: MTLTexture?
    private var rightEyeColorTexture: MTLTexture?
    private var leftEyeDepthTexture: MTLTexture?
    private var rightEyeDepthTexture: MTLTexture?
    private var anaglyphComputePipelineState: MTLComputePipelineState?
    private var lrrlComputePipelineState: MTLComputePipelineState?
    private var sbsComputePipelineState: MTLComputePipelineState?
    private var interlacedComputePipelineState: MTLComputePipelineState?
    private var copyComputePipelineState: MTLComputePipelineState?

    public init?(_ metalKitView: MTKView) {
        self.device = metalKitView.device!
        guard let queue = self.device.makeCommandQueue() else { return nil }
        self.commandQueue = queue
        self.metalKitView = metalKitView
        metalKitView.colorPixelFormat = MTLPixelFormat.bgra8Unorm
        metalKitView.depthStencilPixelFormat = MTLPixelFormat.depth32Float
        metalKitView.sampleCount = 1
        metalKitView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        metalKitView.preferredFramesPerSecond = 60
        metalKitView.framebufferOnly = false
        metalKitView.isPaused = true
        metalKitView.enableSetNeedsDisplay = true
        super.init()
    }

    func applyCameraPose(_ pose: CameraPose) {
        customCameraPosition = pose.position
        customCameraTarget = pose.target
        customCameraUp = pose.up
        fovy = Angle(degrees: Double(pose.fov))
        focus = pose.focus
        depth = pose.depth
        metalKitView.needsDisplay = true
    }

    private func attachSortCompletionRedrawHandler(to splat: SplatRenderer) {
        splat.onSortComplete = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.isExportingVideo else { return }
                self.metalKitView.needsDisplay = true
            }
        }
    }

    public func load(_ model: URL?) async throws {
        guard model != self.model else { return }
        self.model = model

        // 新しいモデルの読み込み開始に伴い、初期化・ソートが完了するまで描画を完全に遮蔽
        isSceneReadyToDisplay = false

        // 古いレンダラーのソーターバックグラウンドタスクとGPUバッファを完全に解放
        splatRenderer?.destroy()
        splatRenderer = nil
        modelBoundingBox = nil
        guard let model else { return }

        let t0 = CFAbsoluteTimeGetCurrent()
        print("[Metal-Load] ⏱ Start loading: \(model.lastPathComponent)")

        let splat = try SplatRenderer(device: device,
                                      colorFormat: metalKitView.colorPixelFormat,
                                      depthFormat: metalKitView.depthStencilPixelFormat,
                                      sampleCount: metalKitView.sampleCount,
                                      maxViewCount: 2,
                                      maxSimultaneousRenders: MetalSceneConstants.maxSimultaneousRenders)

        // 1. 高速ダイレクトリーダー（Fast Path: SPZ v1-v4 / SPZ圧縮 glTF / バイナリ PLY）の試行
        // 1,600万回の中間enum・多重構造体アロケーションを完全撤廃し、ダイレクト展開
        do {
            if let fastSPZ = try FastSPZLoader.tryFastLoad(from: model, device: device) {
                let tFast = CFAbsoluteTimeGetCurrent()
                print("[Metal-Load] ⚡️ Fast SPZ load succeeded (\(fastSPZ.chunk.splatCount) points, SH\(fastSPZ.chunk.shDegree.rawValue)) in \(String(format: "%.3f", tFast - t0))s")
                self.modelBoundingBox = fastSPZ.boundingBox

                attachSortCompletionRedrawHandler(to: splat)
                await splat.addChunk(fastSPZ.chunk, sortByLocality: false)
                splatRenderer = splat
                metalKitView.needsDisplay = true

                let tTotal = CFAbsoluteTimeGetCurrent()
                print("[Metal-Load] ⚡️ Total load time (Fast SPZ Path): \(String(format: "%.3f", tTotal - t0))s")
                return
            } else if let fastGLTF = try GLTFGaussianSplatReader.tryFastLoad(from: model, device: device) {
                let tFast = CFAbsoluteTimeGetCurrent()
                print("[Metal-Load] ⚡️ Fast glTF-SPZ load succeeded (\(fastGLTF.chunk.splatCount) points, SH\(fastGLTF.chunk.shDegree.rawValue)) in \(String(format: "%.3f", tFast - t0))s")
                self.modelBoundingBox = fastGLTF.boundingBox

                attachSortCompletionRedrawHandler(to: splat)
                await splat.addChunk(fastGLTF.chunk, sortByLocality: false)
                splatRenderer = splat
                metalKitView.needsDisplay = true

                let tTotal = CFAbsoluteTimeGetCurrent()
                print("[Metal-Load] ⚡️ Total load time (Fast glTF-SPZ Path): \(String(format: "%.3f", tTotal - t0))s")
                return
            } else if let fastResult = try FastSplatPLYReader.tryFastLoad(from: model, device: device) {
                let tFast = CFAbsoluteTimeGetCurrent()
                print("[Metal-Load] ⚡️ Fast direct load succeeded (\(fastResult.chunk.splatCount) points) in \(String(format: "%.3f", tFast - t0))s")
                self.modelBoundingBox = fastResult.boundingBox

                attachSortCompletionRedrawHandler(to: splat)
                await splat.addChunk(fastResult.chunk, sortByLocality: false)
                splatRenderer = splat
                metalKitView.needsDisplay = true

                let tTotal = CFAbsoluteTimeGetCurrent()
                print("[Metal-Load] ⚡️ Total load time (Fast Path): \(String(format: "%.3f", tTotal - t0))s")
                return
            } else {
                print("[Metal-Load] ℹ️ Fast direct load skipped (non-binary or non-standard PLY/SPZ). Falling back...")
            }
        } catch {
            print("[Metal-Load] ⚠️ Fast direct load error: \(error). Falling back...")
        }

        // 2. フォールバック: 従来の汎用リーダー（ASCIIや非標準PLY用）
        print("[Metal-Load] ℹ️ Falling back to generic AutodetectSceneReader...")
        let reader = try AutodetectSceneReader(model)
        let points = try await reader.readAll()

        var bbox = MetalBoundingBox()
        for p in points {
            bbox.expand(by: SIMD3<Float>(p.position.x, p.position.y, p.position.z))
        }
        self.modelBoundingBox = bbox

        let chunk = try SplatChunk(device: device, from: points)

        attachSortCompletionRedrawHandler(to: splat)
        await splat.addChunk(chunk, sortByLocality: false)
        splatRenderer = splat
        metalKitView.needsDisplay = true
        let tTotal = CFAbsoluteTimeGetCurrent()
        print("[Metal-Load] ⏱ Total load time (Fallback): \(String(format: "%.3f", tTotal - t0))s")
    }

    public struct StereoBudgetResult {
        public var focus: Float
        public var depth: Float
        public var zNear: Float
        public var zFar: Float
        public var zZPP: Float
    }

    /// 前駆・後背視差（飛び出し比率: -1.0〜+1.0）に基づくシーン深度スパンおよびゼロ視差面距離 (ZPP) の幾何学的解析
    public func analyzeSceneDepthSpan(customPopOutRatio: Float? = nil) -> (zNear: Float, zFar: Float, zZPP: Float)? {
        guard let pos = customCameraPosition, let tgt = customCameraTarget else { return nil }
        let defaultDistance = simd_distance(pos, tgt)
        let forward = normalize(tgt - pos)
        let effectivePopOutRatio = max(-0.25, min(1.75, customPopOutRatio ?? popOutRatio))

        guard let baseBBox = modelBoundingBox else {
            let zNear = max(0.5, defaultDistance * 0.7)
            let zFar = defaultDistance * 1.5
            let zZPP = zNear + effectivePopOutRatio * (zFar - zNear)
            return (zNear, zFar, zZPP)
        }

        let worldBBox = baseBBox.applying(modelMatrix)
        let corners: [SIMD3<Float>] = [
            SIMD3<Float>(worldBBox.minPoint.x, worldBBox.minPoint.y, worldBBox.minPoint.z),
            SIMD3<Float>(worldBBox.maxPoint.x, worldBBox.minPoint.y, worldBBox.minPoint.z),
            SIMD3<Float>(worldBBox.minPoint.x, worldBBox.maxPoint.y, worldBBox.minPoint.z),
            SIMD3<Float>(worldBBox.maxPoint.x, worldBBox.maxPoint.y, worldBBox.minPoint.z),
            SIMD3<Float>(worldBBox.minPoint.x, worldBBox.minPoint.y, worldBBox.maxPoint.z),
            SIMD3<Float>(worldBBox.maxPoint.x, worldBBox.minPoint.y, worldBBox.maxPoint.z),
            SIMD3<Float>(worldBBox.minPoint.x, worldBBox.maxPoint.y, worldBBox.maxPoint.z),
            SIMD3<Float>(worldBBox.maxPoint.x, worldBBox.maxPoint.y, worldBBox.maxPoint.z)
        ]

        var zMin: Float = .infinity
        var zMax: Float = -.infinity
        for c in corners {
            let d = dot(c - pos, forward)
            if d > 0.2 {
                zMin = min(zMin, d)
                zMax = max(zMax, d)
            }
        }

        if zMin == .infinity || zMax <= zMin {
            let closestPoint = worldBBox.clamp(pos)
            zMin = max(0.5, simd_distance(pos, closestPoint))
            zMax = zMin + 1.0
        }

        // 主被写体（人物）の前面（胸元・手前）深度の特定：
        // 人物の解剖学的プロファイルとして、胸元・手先は注視点（顔）から手前に約 12%〜15% (defaultDistance * 0.86〜0.88) に位置する。
        // 机の最前端や画面外の浮遊ゴミを拾いすぎないよう、注視点に対して自然な被写体前面を算出
        let realisticFront: Float
        if zMin != .infinity && zMin > 0.2 {
            realisticFront = max(defaultDistance * 0.85, min(zMin, defaultDistance * 0.90))
        } else {
            realisticFront = defaultDistance * 0.875
        }

        let realisticBack = min(max(defaultDistance * 1.20, zMax), defaultDistance * 1.45)
        let span = max(0.3, realisticBack - realisticFront)

        // 飛び出し比率 (-1.0: 奥引き込み100% 〜 0.0: 手前0%/奥100% 〜 +1.0: 手前100%/奥0%)
        // ratio = 0.0 のとき: zZPP = realisticFront (女性の胸元・手前がぴったりズレゼロ・画面位置！)
        // ratio = 1.0 のとき: zZPP = realisticFront + 1.0 * span ≒ realisticBack (女性の全身が自然に手前に浮き出る！)
        // ratio = -1.0 のとき: zZPP = realisticFront - 1.0 * span (被写体全体が画面の奥に引き込まれる箱庭・額縁演出！)
        let zZPP = max(0.1, realisticFront + effectivePopOutRatio * span)
        return (realisticFront, realisticBack, zZPP)
    }

    /// 指定した深度距離 zZPP において視差が完全にゼロ（ピント合致・ゼロ視差面）となる Focus 値を幾何学的に厳密算出
    public func focusForZeroParallax(at zZPP: Float, depthValue: Float? = nil) -> Float {
        guard let pos = customCameraPosition, let tgt = customCameraTarget else { return focus }
        let distance: Float = max(0.1, simd_distance(pos, tgt))
        let effectiveDepth: Float = depthValue ?? depth
        let dpt: Float = 100.0 + (effectiveDepth - 30.0) * (10.0 / 3.0)

        // Looking Glass multi-view camera geometry (MetalSceneRenderer 632-646)
        let numViews: Float = 12.0
        let startDeg: Float = -20.0
        let endDeg: Float = 20.0
        let fracR: Float = (numViews * 0.5 + dpt / 200.0) / (numViews - 1.0)
        let degR: Float = startDeg + (endDeg - startDeg) * fracR
        let radR: Float = degR * (.pi / 180.0)
        let offsetXR: Float = distance * tanf(radR)

        // ターゲット距離 (distance) で視差ゼロとなる基本 Focus
        let nominalZeroFocus: Float = -60.0 - (effectiveDepth - 30.0) * 2.0
        
        // 任意の深度 zZPP で視差ゼロとなる厳密な物理オフセット:
        // eyeShift = offsetXR * (1.0 - distance / zZPP)
        // dltx = eyeShift * 1000.0
        let clampedZ = max(0.1, zZPP)
        let optimalFocus = nominalZeroFocus + 1000.0 * offsetXR * (1.0 - distance / clampedZ)
        
        return max(-300.0, min(300.0, round(optimalFocus)))
    }

    /// 飛び出し比率 0%（手前0%:奥100%）における絶対基準フォーカス値を算出・更新
    public func updateBaseFocusForZeroPopOut() {
        guard let (zFront, _, _) = analyzeSceneDepthSpan(customPopOutRatio: 0.0) else { return }
        self.baseFocus = focusForZeroParallax(at: zFront)
    }

    /// 指定した飛び出し比率における相対フォーカス（ステレオウィンドウ値: -25%〜+25%）を算出
    public func relativeFocusForPopOutRatio(_ ratio: Float) -> Float {
        if baseFocus == 0.0 {
            updateBaseFocusForZeroPopOut()
        }
        guard let (_, _, zZPP) = analyzeSceneDepthSpan(customPopOutRatio: ratio) else { return 0.0 }
        let absoluteFocus = focusForZeroParallax(at: zZPP)
        return round(absoluteFocus - baseFocus)
    }

    /// 指定した相対フォーカス（ステレオウィンドウ値）から飛び出し比率（-0.25〜+1.75）を逆算
    public func popOutRatioForRelativeFocus(_ relFocus: Float) -> Float {
        if baseFocus == 0.0 {
            updateBaseFocusForZeroPopOut()
        }
        guard let (_, _, maxZPP) = analyzeSceneDepthSpan(customPopOutRatio: 1.0),
              let (_, _, minZPP) = analyzeSceneDepthSpan(customPopOutRatio: -1.0) else { return 0.0 }
        let maxRelFocus = focusForZeroParallax(at: maxZPP) - baseFocus
        let minRelFocus = focusForZeroParallax(at: minZPP) - baseFocus
        if relFocus >= 0.0 {
            if maxRelFocus <= 0.0 { return 0.0 }
            let ratio = (relFocus / maxRelFocus) * 1.0
            return max(0.0, min(1.75, ratio))
        } else {
            if minRelFocus >= 0.0 { return 0.0 }
            let ratio = (relFocus / minRelFocus) * (-1.0)
            return max(-0.25, min(0.0, ratio))
        }
    }

    /// 被写体深度で左右視差が完全にゼロ（ピント合致・ゼロ視差面）となる厳密な幾何学フォーカス自動算出
    @discardableResult
    public func calculateCenterAutoFocus(customPopOutRatio: Float? = nil) -> Float {
        guard let pos = customCameraPosition, let tgt = customCameraTarget else { return focus }
        let defaultDistance = simd_distance(pos, tgt)

        // 浮遊ノイズやゴミ点群を排除し、主被写体の前面（胸元・鼻先）深度を特定
        // 被写体前面を画面の窓面（ゼロ視差面）に合致させることで、飛び出しによる二重像を完全に解消
        let targetZ: Float
        if let (zFront, _, _) = analyzeSceneDepthSpan(customPopOutRatio: 0.0) {
            targetZ = zFront
        } else {
            targetZ = defaultDistance * 0.875
        }

        // 幾何学的に厳密なフォーカス値を算出（被写体深度 targetZ で左右視差が完全にゼロになる Focus）
        let clampedFocus = focusForZeroParallax(at: targetZ)
        self.focus = clampedFocus
        metalKitView.needsDisplay = true
        return clampedFocus
    }

    /// インテリジェント・オートデプスバジェット（設定された飛び出し比率によるFocusと快適ベースDepthの同時最適化）
    @discardableResult
    public func calculateGoldenRatioStereoBudget(customPopOutRatio: Float? = nil) -> StereoBudgetResult {
        let (zMin, zFar, _) = analyzeSceneDepthSpan(customPopOutRatio: customPopOutRatio) ?? (1.2, 2.4, 1.2)
        // パーシバル快適帯域（視差角約 0.73° = エメラルドグリーン）を満たす推奨 depth
        let optimalDepth: Float = 12.0
        self.depth = optimalDepth

        updateBaseFocusForZeroPopOut()
        let ratio = customPopOutRatio ?? popOutRatio
        let relFocus = relativeFocusForPopOutRatio(ratio)
        self.focus = relFocus
        metalKitView.needsDisplay = true
        return StereoBudgetResult(focus: relFocus, depth: optimalDepth, zNear: zMin, zFar: zFar, zZPP: zMin)
    }

    /// ML-Sharp 元画像構図の完全幾何学的復元（スタンドオフ距離 3.0 によるステレオ視差と構図の両立）
    /// ML-Sharp 元画像構図の完全幾何学的復元（元画像カメラ位置 (0, 0, 0) と完全同一画角によるはみ出しゼロの正確な構図再現）
    public func autoMatchSourceView(aspect: Double) {
        // モデルオフセット & スケール & 傾きのリセット
        modelOffsetX = 0.0
        modelOffsetY = 0.0
        modelOffsetZ = 0.0
        modelScale = 1.0
        roll = 0.0

        // モデルのバウンディングボックスから被写体の深度およびアスペクト比を特定
        let (targetZ, modelAspect): (Double, Double) = {
            if let bbox = modelBoundingBox {
                let w = max(0.01, bbox.maxPoint.x - bbox.minPoint.x)
                let h = max(0.01, bbox.maxPoint.y - bbox.minPoint.y)
                let minZ = Double(bbox.minPoint.z)
                let maxZ = Double(bbox.maxPoint.z)
                let zFront = max(0.2, minZ)
                let zBack = min(50.0, max(zFront, maxZ))
                // 被写体（人物）が存在する前面領域（zFront + 約0.6m）を注視点深度とする
                let tZ = min(zFront + 0.6, (zFront + zBack) * 0.5)
                let asp = Double(w / h)
                return (tZ, asp > 0.1 ? asp : (aspect > 0 ? aspect : 16.0 / 9.0))
            }
            return (1.8, aspect > 0 ? aspect : 16.0 / 9.0)
        }()

        // ML-Sharp の基準焦点距離 fx = fy = W (元画像幅) に基づく完全画角復元
        // 元画像の水平半画角 tan(fovx/2) = 0.5 (fovx ≒ 53.13度)
        // 元画像全体が画面内に100%収まり、頭や足元、左右がはみ出さない（Contain/Fit）よう計算
        let viewAspect = aspect > 0 ? aspect : modelAspect
        let optimalFovDeg: Double
        if viewAspect >= modelAspect {
            // 画面がモデルより横長: 垂直画角を元画像に完全一致させる（左右に余白、上下はピッタリ収まる）
            let halfTanY = 0.5 / modelAspect
            optimalFovDeg = 2.0 * atan(halfTanY) * 180.0 / .pi
        } else {
            // 画面がモデルより縦長: 水平画角を元画像に完全一致させる（上下に余白、左右はピッタリ収まる）
            let halfTanY = 0.5 / viewAspect
            optimalFovDeg = 2.0 * atan(halfTanY) * 180.0 / .pi
        }
        let clampedFov = max(10.0, min(100.0, optimalFovDeg))

        fovy = Angle(degrees: clampedFov)
        // 元画像カメラ位置は原点 (0, 0, 0)、注視点は被写体深度 (0, 0, targetZ)
        customCameraPosition = SIMD3<Float>(0, 0, 0)
        customCameraTarget = SIMD3<Float>(0, 0, Float(targetZ))
        customCameraUp = SIMD3<Float>(0, -1, 0)

        // 自動ステレオウィンドウ調整を実行（主被写体および手前オブジェクトの前面深度に合致させ、飛び出し二重像をゼロにして奥に美しく広げる）
        calculateCenterAutoFocus(customPopOutRatio: 0.0)
        metalKitView.needsDisplay = true
    }

    /// 現在のカメラ位置・ステレオ設定に基づき、最新のカメラ姿勢をソーターに即時渡し、
    /// そのカメラ姿勢でのソート完了を確実に待機する
    public func requestSortForCurrentCamera(completion: @escaping @Sendable () -> Void) {
        guard let splatRenderer else {
            completion()
            return
        }
        let (leftViewport, rightViewport) = (displayMode == .sbs) ? sbsEyeViewports : fullSizeEyeViewports
        splatRenderer.updateSortPose(forViewports: [leftViewport, rightViewport], force: true)
        splatRenderer.afterNextSort(completion)
    }

    private func makeFullEyeViewports(for size: CGSize) -> (left: SplatRenderer.ViewportDescriptor, right: SplatRenderer.ViewportDescriptor) {
        let width = Int(size.width)
        let height = Int(size.height)
        let aspect = Float(size.width / max(1.0, size.height))
        let pairFull = computeSplatStereoCameras(aspectRatio: aspect)
        let viewport = MTLViewport(originX: 0, originY: 0, width: size.width, height: size.height, znear: 0, zfar: 1)
        let screenSize = SIMD2(x: width, y: height)
        return (
            SplatRenderer.ViewportDescriptor(viewport: viewport, projectionMatrix: pairFull.leftProj, viewMatrix: pairFull.leftView, screenSize: screenSize),
            SplatRenderer.ViewportDescriptor(viewport: viewport, projectionMatrix: pairFull.rightProj, viewMatrix: pairFull.rightView, screenSize: screenSize)
        )
    }

    private func makeSBSEyeViewports(for size: CGSize) -> (left: SplatRenderer.ViewportDescriptor, right: SplatRenderer.ViewportDescriptor) {
        let width = Int(size.width)
        let height = Int(size.height)
        let fullAspect = Float(size.width / max(1.0, size.height))
        let eyeAspect = isHalfSBS ? fullAspect : (fullAspect / 2.0)
        let pairSBS = computeSplatStereoCameras(aspectRatio: eyeAspect)
        let viewport = MTLViewport(originX: 0, originY: 0, width: size.width, height: size.height, znear: 0, zfar: 1)
        let screenSize = SIMD2(x: width, y: height)
        return (
            SplatRenderer.ViewportDescriptor(viewport: viewport, projectionMatrix: pairSBS.leftProj, viewMatrix: pairSBS.leftView, screenSize: screenSize),
            SplatRenderer.ViewportDescriptor(viewport: viewport, projectionMatrix: pairSBS.rightProj, viewMatrix: pairSBS.rightView, screenSize: screenSize)
        )
    }

    private func exportSortReferenceViewports(for size: CGSize, isSpatial: Bool, force2D: Bool) -> [SplatRenderer.ViewportDescriptor] {
        if isSpatial {
            let (left, right) = makeFullEyeViewports(for: size)
            return [left, right]
        }
        let effectiveMode = force2D ? MetalDisplayMode.twoD : displayMode
        switch effectiveMode {
        case .twoD:
            return [makeFullEyeViewports(for: size).left]
        case .sbs:
            let (left, right) = makeSBSEyeViewports(for: size)
            return [left, right]
        case .lrrl, .interlaced, .grayAnaglyph, .colorAnaglyph, .duboisAnaglyph:
            let (left, right) = makeFullEyeViewports(for: size)
            return [left, right]
        }
    }

    /// 動画エクスポート時の解像度・表示モードに一致するカメラ姿勢で深度ソートを強制実行し、完了を待機する
    public func prepareExportSort(targetSize: CGSize,
                                  isSpatial: Bool,
                                  force2D: Bool = false,
                                  completion: @escaping @Sendable () -> Void) {
        guard let splatRenderer else {
            completion()
            return
        }
        let refViewports = exportSortReferenceViewports(for: targetSize, isSpatial: isSpatial, force2D: force2D)
        splatRenderer.updateSortPose(forViewports: refViewports, force: true)
        splatRenderer.afterNextSort(completion)
    }

    /// Rotation that turns SHARP model axes upright (flip Y and Z by rotating 180 deg around X).
    private var sharpUpCalibration: matrix_float4x4 {
        matrix4x4_rotation(radians: .pi, axis: SIMD3<Float>(1, 0, 0))
    }

    private var modelMatrix: matrix_float4x4 {
        let t = matrix4x4_translation(modelOffsetX, modelOffsetY, modelOffsetZ)
        let s = matrix4x4_scale(modelScale, modelScale, modelScale)
        return t * s
    }

    private var baseCameraVectors: (eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>, right: SIMD3<Float>, forward: SIMD3<Float>) {
        if let pos = customCameraPosition, let tgt = customCameraTarget {
            let forward = tgt - pos
            let fwdNorm = length(forward) > 0.0001 ? normalize(forward) : SIMD3<Float>(0, 0, 1)

            // 3DGSのワールド基準上ベクトルは (0, -1, 0)。
            // カメラロール角 roll (度) を反映したワールド上方向ベクトルを一意に生成する。
            let radRoll = roll * Float.pi / 180.0
            let worldUp = SIMD3<Float>(sinf(radRoll), -cosf(radRoll), 0.0)

            // カメラの右方向（視線とワールド上方向の外積 -> 水平スイング時も常に完全な水平を維持）
            var right = cross(fwdNorm, worldUp)
            if length(right) < 0.0001 {
                right = SIMD3<Float>(1, 0, 0)
            } else {
                right = normalize(right)
            }

            // カメラの上方向（直交化）
            let realUp = normalize(cross(right, fwdNorm))
            return (pos, tgt, realUp, right, fwdNorm)
        } else {
            let eye = SIMD3<Float>(panX, panY, -distance)
            let tgt = SIMD3<Float>(panX, panY, 0)
            let forward = SIMD3<Float>(0, 0, 1)

            let radRoll = roll * Float.pi / 180.0
            let worldUp = SIMD3<Float>(sinf(radRoll), -cosf(radRoll), 0.0)

            var right = cross(forward, worldUp)
            if length(right) < 0.0001 {
                right = SIMD3<Float>(1, 0, 0)
            } else {
                right = normalize(right)
            }
            let realUp = normalize(cross(right, forward))
            return (eye, tgt, realUp, right, forward)
        }
    }

    private struct SplatStereoCameraPair {
        let leftView: matrix_float4x4
        let rightView: matrix_float4x4
        let leftProj: matrix_float4x4
        let rightProj: matrix_float4x4
    }

    /// Computes left and right eye cameras using SplatStereo's exact WebGL/Three.js StereoCamera2 algorithm.
    private func computeSplatStereoCameras(aspectRatio: Float) -> SplatStereoCameraPair {
        let (eye, tgt, up, right, _) = baseCameraVectors
        let distance: Float = max(0.1, length(tgt - eye))
        let radFov: Float = Float(fovy.radians)
        let size: Float = 2.0 * distance * tanf(0.5 * radFov)

        // 通常モードにおける多眼角度サンプリングおよび視差パラメータ
        let dltx: Float = 60.0 + effectiveFocus + (depth - 30.0) * (16.0 / 8.0)
        let dpt: Float = 100.0 + (depth - 30.0) * (10.0 / 3.0)
        let eyeShift: Float = dltx * 0.001

        // Looking Glass multi-view angle sampling (viewCone = 40 deg, numViews = 12) (gaus3d.html 3546-3591)
        let numViews: Float = 12.0
        let startDeg: Float = -20.0
        let endDeg: Float = 20.0

        let fracL: Float = (numViews * 0.5 - dpt / 200.0) / (numViews - 1.0)
        let degL: Float = startDeg + (endDeg - startDeg) * fracL
        let radL: Float = degL * (.pi / 180.0)
        let normOffsetXL = distance * tanf(radL)

        let fracR: Float = (numViews * 0.5 + dpt / 200.0) / (numViews - 1.0)
        let degR: Float = startDeg + (endDeg - startDeg) * fracR
        let radR: Float = degR * (.pi / 180.0)
        let normOffsetXR = distance * tanf(radR)

        // ステレオウィンドウ（effectiveFocus）で左右視差がゼロになる幾何学的物理深度 Z_zero
        let deltaX = normOffsetXR - normOffsetXL
        let denom = deltaX - 2.0 * eyeShift
        let standardZeroDistance: Float
        if abs(denom) > 0.0001 {
            let zCalc = (distance * deltaX) / denom
            standardZeroDistance = (zCalc > 0.1 && zCalc < 50.0) ? zCalc : distance
        } else {
            standardZeroDistance = distance
        }
        self.currentZeroParallaxDistance = standardZeroDistance

        let offsetXL: Float
        let offsetXR: Float
        let shearXL: Float
        let shearXR: Float

        if isCinemaRigMode {
            // 物理シネマ・リグ: 歪みゼロ・左右完全対称な平行光軸＋フィルムシフト
            // 1. 物理基線長 t [m] (外側ステレオベース depth から直接換算: depth 12.0 = 64.0mm)
            let rawInteraxial = Float(StereoErgonomics.interaxialMmFromDepth(Double(depth)))
            let safeInteraxial = rawInteraxial.isFinite ? max(1.0, min(250.0, rawInteraxial)) : 64.0
            let tMeters: Float = safeInteraxial * 0.001
            let halfBase: Float = tMeters * 0.5
            offsetXL = -halfBase
            offsetXR = +halfBase

            // 2. ゼロ視差面収束距離 Z_ZPP [m]
            // ステレオウィンドウ（フォーカス）位置と幾何学的に 100% 完全連動
            let zZPP: Float = standardZeroDistance.isFinite && standardZeroDistance > 0.1 ? max(0.2, min(50.0, standardZeroDistance)) : distance

            // 3. ゼロ視差面における視錐台の半幅
            // tanHalfFovX = aspectRatio * tan(0.5 * radFov)
            let tanHalfFovY = tanf(0.5 * radFov)
            let tanHalfFovX = aspectRatio * tanHalfFovY
            let halfFrustumWidthAtZPP = max(0.01, zZPP * tanHalfFovX)

            // 4. ピュア・オフアキシス・シアー値 (発散・NaN防止・幾何学的歪みゼロ)
            // 左カメラは左(-halfBase)に移動するため、ゼロ視差面で光軸が交差するように視錐台を右(+シアー)に偏心させる
            let calcShearL = +halfBase / halfFrustumWidthAtZPP
            let calcShearR = -halfBase / halfFrustumWidthAtZPP
            shearXL = calcShearL.isFinite ? calcShearL : 0.0
            shearXR = calcShearR.isFinite ? calcShearR : 0.0
        } else {
            // 過去のプロジェクトとの100%完全後方互換モード (Looking Glass多眼近似アルゴリズム)
            // 過去に作成・保存された全プロジェクトおよびキーフレームのステレオ感・ピント位置を寸分違わず完全に再現
            offsetXL = normOffsetXL
            offsetXR = normOffsetXR

            // Asymmetric frustum off-axis shear elements[8]
            let frustumWidth: Float = size * aspectRatio
            shearXL = -2.0 * (offsetXL + eyeShift) / max(0.0001, frustumWidth)
            shearXR = -2.0 * (offsetXR - eyeShift) / max(0.0001, frustumWidth)
        }

        // Eye view matrices
        let rawLeftView: matrix_float4x4
        let rawRightView: matrix_float4x4
        if customCameraPosition != nil {
            let leftEyePos = eye + right * offsetXL
            let leftEyeTarget = tgt + right * offsetXL
            rawLeftView = matrix_look_at(eye: leftEyePos, target: leftEyeTarget, up: up) * modelMatrix
            let rightEyePos = eye + right * offsetXR
            let rightEyeTarget = tgt + right * offsetXR
            rawRightView = matrix_look_at(eye: rightEyePos, target: rightEyeTarget, up: up) * modelMatrix
        } else {
            let rotationMatrix = matrix4x4_rotation(radians: Float(pitch.radians), axis: SIMD3<Float>(1, 0, 0))
                * matrix4x4_rotation(radians: Float(yaw.radians), axis: MetalSceneConstants.rotationAxis)
            rawLeftView = matrix4x4_translation(panX + offsetXL, panY, -distance) * rotationMatrix * sharpUpCalibration * modelMatrix
            rawRightView = matrix4x4_translation(panX + offsetXR, panY, -distance) * rotationMatrix * sharpUpCalibration * modelMatrix
        }

        let rawLeftProj = matrix_perspective_right_hand(fovyRadians: radFov, aspectRatio: aspectRatio,
                                                        nearZ: 0.1, farZ: MetalSceneConstants.farZ,
                                                        shearX: shearXL)
        let rawRightProj = matrix_perspective_right_hand(fovyRadians: radFov, aspectRatio: aspectRatio,
                                                         nearZ: 0.1, farZ: MetalSceneConstants.farZ,
                                                         shearX: shearXR)

        // Handle left/right swap
        let leftView = swapEyes ? rawRightView : rawLeftView
        let rightView = swapEyes ? rawLeftView : rawRightView
        let leftProj = swapEyes ? rawRightProj : rawLeftProj
        let rightProj = swapEyes ? rawLeftProj : rawRightProj

        return SplatStereoCameraPair(leftView: leftView, rightView: rightView, leftProj: leftProj, rightProj: rightProj)
    }

    private var centerViewport: SplatRenderer.ViewportDescriptor {
        let (eye, tgt, up, _, _) = baseCameraVectors
        let viewMatrix: matrix_float4x4
        if customCameraPosition != nil {
            viewMatrix = matrix_look_at(eye: eye, target: tgt, up: up) * modelMatrix
        } else {
            let rotationMatrix = matrix4x4_rotation(radians: Float(pitch.radians), axis: SIMD3<Float>(1, 0, 0))
                * matrix4x4_rotation(radians: Float(yaw.radians), axis: MetalSceneConstants.rotationAxis)
            let translationMatrix = matrix4x4_translation(panX, panY, -distance)
            viewMatrix = translationMatrix * rotationMatrix * sharpUpCalibration * modelMatrix
        }
        let projectionMatrix = matrix_perspective_right_hand(fovyRadians: Float(fovy.radians),
                                                             aspectRatio: Float(drawableSize.width / max(1, drawableSize.height)),
                                                             nearZ: 0.1,
                                                             farZ: MetalSceneConstants.farZ,
                                                             shearX: 0)
        let viewport = MTLViewport(originX: 0, originY: 0, width: drawableSize.width, height: drawableSize.height, znear: 0, zfar: 1)
        return SplatRenderer.ViewportDescriptor(viewport: viewport,
                                                projectionMatrix: projectionMatrix,
                                                viewMatrix: viewMatrix,
                                                screenSize: SIMD2(x: Int(drawableSize.width), y: Int(drawableSize.height)))
    }

    private var sbsEyeViewports: (left: SplatRenderer.ViewportDescriptor, right: SplatRenderer.ViewportDescriptor) {
        makeSBSEyeViewports(for: drawableSize)
    }

    private var fullSizeEyeViewports: (left: SplatRenderer.ViewportDescriptor, right: SplatRenderer.ViewportDescriptor) {
        let fullAspect = Float(drawableSize.width / max(1.0, drawableSize.height))
        let pair = computeSplatStereoCameras(aspectRatio: fullAspect)
        let screenSize = SIMD2(x: Int(drawableSize.width), y: Int(drawableSize.height))
        let viewport = MTLViewport(originX: 0, originY: 0, width: drawableSize.width, height: drawableSize.height, znear: 0, zfar: 1)
        return (
            SplatRenderer.ViewportDescriptor(viewport: viewport, projectionMatrix: pair.leftProj, viewMatrix: pair.leftView, screenSize: screenSize),
            SplatRenderer.ViewportDescriptor(viewport: viewport, projectionMatrix: pair.rightProj, viewMatrix: pair.rightView, screenSize: screenSize)
        )
    }

    public func orbit(deltaX: Float, deltaY: Float, viewHeight: Float = 600.0, swingPivot: Float = 0.0) {
        guard let pos = customCameraPosition, let tgt = customCameraTarget else { return }
        let vHeight = max(100.0, viewHeight)
        let s = swingPivot
        var pivotDist: Float = 0
        var originalTarget: SIMD3<Float>? = nil
        var distance: Float = 0

        let currentDir = tgt - pos
        distance = length(currentDir)
        let dirNorm = distance > 0.0001 ? currentDir / distance : SIMD3<Float>(0, 0, 1)

        let pivotTarget: SIMD3<Float>
        if abs(s) > 0.001 {
            if s >= 0.0 {
                pivotDist = powf(s, 1.5) * distance * 20.0
            } else {
                pivotDist = max(-1.0, s) * 0.8 * distance
            }
            originalTarget = tgt
            pivotTarget = tgt + dirNorm * pivotDist
        } else {
            pivotTarget = tgt
        }

        // Exact Three.js OrbitControls angle step: 2 * PI * delta / clientHeight
        let angleX = 2.0 * Float.pi * deltaX / vHeight
        let angleY = 2.0 * Float.pi * deltaY / vHeight

        let radRoll = roll * Float.pi / 180.0
        let upAxis = SIMD3<Float>(sinf(radRoll), -cosf(radRoll), 0.0)
        var rel = pos - pivotTarget

        // Horizontal rotation around upAxis
        let rotH = matrix4x4_rotation(radians: angleX, axis: upAxis)
        let vH = rotH * SIMD4<Float>(rel.x, rel.y, rel.z, 0)
        rel = SIMD3<Float>(vH.x, vH.y, vH.z)

        // Vertical rotation around right axis
        let fwd = length(rel) > 0.0001 ? normalize(rel) : SIMD3<Float>(0, 0, 1)
        var right = cross(fwd, upAxis)
        if length(right) < 0.0001 { right = SIMD3<Float>(1, 0, 0) } else { right = normalize(right) }
        let rotV = matrix4x4_rotation(radians: angleY, axis: right)
        let vV = rotV * SIMD4<Float>(rel.x, rel.y, rel.z, 0)
        rel = SIMD3<Float>(vV.x, vV.y, vV.z)

        let newPos = pivotTarget + rel

        // Swing Pivot Restoration: restore target so that distance from new camera position is preserved
        if abs(s) > 0.001, originalTarget != nil {
            let newDir = length(pivotTarget - newPos) > 0.0001 ? normalize(pivotTarget - newPos) : dirNorm
            customCameraPosition = newPos
            customCameraTarget = newPos + newDir * distance
        } else {
            customCameraPosition = newPos
            customCameraTarget = pivotTarget
        }

        metalKitView.needsDisplay = true
    }

    public func pan(deltaX: Float, deltaY: Float, viewHeight: Float = 600.0) {
        guard let pos = customCameraPosition, let tgt = customCameraTarget else { return }
        let (eye, target, up, right, _) = baseCameraVectors
        let currentDist = max(0.1, length(target - eye))
        let targetDistance = currentDist * tanf(Float(fovy.radians) * 0.5)
        let vHeight = max(100.0, viewHeight)

        // Exact match with OrbitControls3d.js _pan(): 2 * delta * targetDistance / clientHeight
        let panXAmount = 2.0 * deltaX * targetDistance / vHeight
        let panYAmount = 2.0 * deltaY * targetDistance / vHeight

        let shift = right * (-panXAmount) + up * panYAmount
        customCameraPosition = pos + shift
        customCameraTarget = tgt + shift
        metalKitView.needsDisplay = true
    }

    public var currentCameraState: (theta: Double, phi: Double, x: Double, y: Double, z: Double) {
        let pos = customCameraPosition ?? SIMD3<Float>(0, 0, -3.0)
        let tgt = customCameraTarget ?? SIMD3<Float>(0, 0, 0)
        let rel = pos - tgt
        let radius = max(0.001, length(rel))
        var thetaRad = atan2(Double(rel.x), Double(rel.z))
        if thetaRad < 0 { thetaRad += 2 * .pi }
        let phiRad = acos(max(-1.0, min(1.0, Double(rel.y) / Double(radius))))
        return (
            theta: thetaRad * 180.0 / .pi,
            phi: phiRad * 180.0 / .pi,
            x: Double(pos.x),
            y: Double(pos.y),
            z: Double(pos.z)
        )
    }

    public func adjustDistance(byFactor factor: Float) {
        if let pos = customCameraPosition, let tgt = customCameraTarget {
            let rel = pos - tgt
            let newRel = rel * factor
            customCameraPosition = tgt + newRel
            metalKitView.needsDisplay = true
            return
        }
        distance = min(max(distance * factor, MetalSceneConstants.minOrbitDistance), MetalSceneConstants.maxOrbitDistance)
        metalKitView.needsDisplay = true
    }

    func applyBookmark(_ b: Bookmark) {
        if b.position.count >= 3 {
            customCameraPosition = SIMD3<Float>(Float(b.position[0]), Float(b.position[1]), Float(b.position[2]))
        }
        if b.target.count >= 3 {
            customCameraTarget = SIMD3<Float>(Float(b.target[0]), Float(b.target[1]), Float(b.target[2]))
        }
        roll = Float(b.roll)
        let radRoll = roll * Float.pi / 180.0
        customCameraUp = SIMD3<Float>(sinf(radRoll), -cosf(radRoll), 0.0)
        fovy = Angle(degrees: b.fov)
        focus = Float(b.focus)
        depth = Float(b.depth)
        popOutRatio = Float(b.stereoPopOutRatio ?? 0.0)
        if let isRig = b.isCinemaRigMode {
            isCinemaRigMode = isRig
        } else {
            isCinemaRigMode = false
        }
        if let interaxial = b.rigInteraxial { rigInteraxial = Float(interaxial) }
        if let conv = b.rigConvergenceDistance { rigConvergenceDistance = Float(conv) }
        brightness = Float(b.brightness ?? 0.0)
        contrast = Float(b.contrast ?? 0.0)
        restoreBlackPoint = Float(b.restoreBlackPoint ?? 0.0)
        if let le = b.lightingEnabled { lightingEnabled = le }
        if let la = b.lightAzimuth { lightAzimuth = la }
        if let lelv = b.lightElevation { lightElevation = lelv }
        if let li = b.lightIntensity { lightIntensity = li }
        if let ai = b.ambientIntensity { ambientIntensity = ai }
        if let sc = b.shadowContrast { shadowContrast = sc }
        metalKitView.needsDisplay = true
    }

    func captureCurrentBookmark() -> Bookmark {
        let (pos, tgt, _, _, _) = baseCameraVectors
        let posArr: [Double] = [Double(pos.x), Double(pos.y), Double(pos.z)]
        let tgtArr: [Double] = [Double(tgt.x), Double(tgt.y), Double(tgt.z)]
        let radRoll = roll * Float.pi / 180.0
        let cleanUp = SIMD3<Float>(sinf(radRoll), -cosf(radRoll), 0.0)
        let upArr: [Double] = [Double(cleanUp.x), Double(cleanUp.y), Double(cleanUp.z)]
        let fovVal: Double = fovy.degrees
        
        var thumbData: Data? = nil
        let snap = renderSnapshot(targetSize: CGSize(width: 240, height: 180), isSpatial: false, force2D: true)
        if let outTex = exportOutputTexture, let cg = outTex.makeCGImage() {
            thumbData = cg.jpegData(compressionQuality: 0.8)
        } else if let img = snap.image ?? snap.leftEye,
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            thumbData = cg.jpegData(compressionQuality: 0.8)
        }

        var b = Bookmark(
            id: UUID(),
            thumbnail: thumbData,
            position: posArr,
            target: tgtArr,
            up: upArr,
            fov: fovVal,
            roll: Double(roll),
            focus: Double(focus),
            depth: Double(depth),
            lightingEnabled: lightingEnabled,
            lightAzimuth: lightAzimuth,
            lightElevation: lightElevation,
            lightIntensity: lightIntensity,
            ambientIntensity: ambientIntensity,
            shadowContrast: shadowContrast
        )
        b.stereoPopOutRatio = Double(popOutRatio)
        b.isCinemaRigMode = isCinemaRigMode
        b.rigInteraxial = Double(rigInteraxial)
        b.rigConvergenceDistance = Double(rigConvergenceDistance)
        b.rigFocalLength = Double(StereoErgonomics.focalLengthMmFromFovDegrees(fovVal))
        b.modelOffsetX = Double(modelOffsetX)
        b.modelOffsetY = Double(modelOffsetY)
        b.modelOffset = Double(modelOffsetZ)
        b.modelScale = Double(modelScale)
        b.brightness = Double(brightness)
        b.contrast = Double(contrast)
        b.restoreBlackPoint = Double(restoreBlackPoint)
        b.fps = 60
        return b
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        drawableSize = size
    }

    public func draw(in view: MTKView) {
        autoreleasepool {
            drawInternal(in: view)
        }
    }

    private func drawInternal(in view: MTKView) {
        // Suppress interactive MTKView redraws during video export so preview rendering cannot contend with export frames or sorter pose
        guard !isExportingVideo else { return }

        // Ensure drawable size stays synchronized with MTKView
        if drawableSize != view.drawableSize {
            drawableSize = view.drawableSize
        }

        // Track FPS
        fpsFrameCount += 1
        let now = Date()
        let elapsed = now.timeIntervalSince(lastFPSComputeTime)
        if elapsed >= 1.0 {
            let computedFPS = Int(round(Double(fpsFrameCount) / elapsed))
            fpsFrameCount = 0
            lastFPSComputeTime = now
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let fpsToReport = (self.metalKitView.isPaused && !self.isPlaying) ? 60 : max(1, computedFPS)
                self.onFPSUpdate?(fpsToReport)
            }
        }

        // Synchronize physical screen vertical offset for interlaced polarized 3D display parity
        if let window = view.window, let screen = window.screen {
            let scale = window.backingScaleFactor
            let viewFrameInWindow = view.convert(view.bounds, to: nil)
            let viewGlobalTop = window.frame.origin.y + viewFrameInWindow.origin.y + viewFrameInWindow.height
            let screenTop = screen.frame.origin.y + screen.frame.height
            let topOffsetInPoints = screenTop - viewGlobalTop
            let pixelOffset = Int(round(topOffsetInPoints * scale))
            self.screenYOffset = UInt32(max(0, pixelOffset))
        }

        // Native bookmark animation evaluation at display refresh rate (60/120fps)
        if isPlaying && !bookmarks.isEmpty {
            let dt = lastFrameTimestamp.map { now.timeIntervalSince($0) } ?? (1.0 / 60.0)
            lastFrameTimestamp = now
            currentPlaybackTime += dt * playbackSpeed

            let cycleDuration = BookmarkAnimationEngine.oneCycleDuration(for: bookmarks, isLoop: isLoopSequence)
            var reachedNonLoopEnd = false
            if !isLoopSequence && cycleDuration > 0 && currentPlaybackTime >= cycleDuration {
                currentPlaybackTime = cycleDuration
                reachedNonLoopEnd = true
            }

            let state = BookmarkAnimationEngine.evaluate(
                at: currentPlaybackTime,
                bookmarks: bookmarks,
                isLoop: isLoopSequence
            )
            customCameraPosition = state.position
            customCameraTarget = state.target
            customCameraUp = state.up
            fovy = Angle(degrees: Double(state.fov))
            focus = state.focus
            depth = state.depth
            brightness = state.brightness
            contrast = state.contrast
            restoreBlackPoint = state.restoreBlackPoint
            lightingEnabled = state.lightingEnabled
            lightAzimuth = state.lightAzimuth
            lightElevation = state.lightElevation
            lightIntensity = state.lightIntensity
            ambientIntensity = state.ambientIntensity
            shadowContrast = state.shadowContrast
            modelOffsetX = state.modelOffsetX
            modelOffsetY = state.modelOffsetY
            modelOffsetZ = state.modelOffsetZ
            modelScale = state.modelScale

            if reachedNonLoopEnd {
                didFinishPlaybackNaturally = true
                metalKitView.isPaused = true
                metalKitView.enableSetNeedsDisplay = true
                DispatchQueue.main.async { [weak self] in
                    self?.onPlaybackFinished?()
                }
            } else if view.isPaused {
                DispatchQueue.main.async { view.needsDisplay = true }
            }
        }

        guard isSceneReadyToDisplay else {
            // シーンの初期化（カメラ・ステレオウィンドウ・初回ソート）が完了するまではスプラットを描画しない！
            // 背景クリアのみ実行して即座に終了することで、未ソート・未初期化ノイズを100%遮断
            if let drawable = view.currentDrawable,
               let rpd = view.currentRenderPassDescriptor,
               let cb = commandQueue.makeCommandBuffer(),
               let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
                enc.endEncoding()
                cb.present(drawable)
                cb.commit()
            }
            return
        }

        guard let splatRenderer, splatRenderer.isReadyToRender else { return }
        guard let drawable = view.currentDrawable else { return }

        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            DispatchQueue.main.async { view.needsDisplay = true }
            return
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            inFlightSemaphore.signal()
            return
        }

        let semaphore = inFlightSemaphore
        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }

        let didRender: Bool
        do {
            switch displayMode {
            case .twoD:
                didRender = try render2D(splatRenderer: splatRenderer,
                                         view: view,
                                         drawableTexture: drawable.texture,
                                         to: commandBuffer)
            case .sbs:
                didRender = try renderSBS(splatRenderer: splatRenderer,
                                          view: view,
                                          drawableTexture: drawable.texture,
                                          to: commandBuffer)
            case .lrrl:
                didRender = try renderLRRL(splatRenderer: splatRenderer,
                                           view: view,
                                           drawableTexture: drawable.texture,
                                           to: commandBuffer)
            case .interlaced:
                didRender = try renderInterlaced(splatRenderer: splatRenderer,
                                                 view: view,
                                                 drawableTexture: drawable.texture,
                                                 to: commandBuffer)
            case .grayAnaglyph, .colorAnaglyph, .duboisAnaglyph:
                didRender = try renderAnaglyph(splatRenderer: splatRenderer,
                                               view: view,
                                               drawableTexture: drawable.texture,
                                               to: commandBuffer)
            }
        } catch {
            Self.log.error("Unable to render scene: \(error.localizedDescription)")
            didRender = false
        }

        if didRender {
            commandBuffer.present(drawable)
        }

        commandBuffer.commit()
    }

    private func render2D(splatRenderer: SplatRenderer,
                          view: MTKView,
                          drawableTexture: MTLTexture,
                          to commandBuffer: MTLCommandBuffer) throws -> Bool {
        ensureOffscreenTextures(colorFormat: view.colorPixelFormat, depthFormat: view.depthStencilPixelFormat)
        guard let leftEyeColorTexture, let leftEyeDepthTexture else { return false }

        let (leftViewport, _) = fullSizeEyeViewports
        let rendered = try splatRenderer.render(viewports: [leftViewport],
                                                colorTexture: leftEyeColorTexture,
                                                colorStoreAction: .store,
                                                depthTexture: leftEyeDepthTexture,
                                                rasterizationRateMap: nil,
                                                renderTargetArrayLength: 0,
                                                updateSortPose: !isPlaying,
                                                splatStep: playbackSplatStep,
                                                lighting: lightingParameters,
                                                to: commandBuffer)
        guard rendered else { return false }

        let pipelineState = try copyPipelineState()
        guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        computeEncoder.label = "2D Color Grading Composite"
        computeEncoder.setComputePipelineState(pipelineState)
        computeEncoder.setTexture(leftEyeColorTexture, index: 0)
        computeEncoder.setTexture(drawableTexture, index: 1)

        var colorParams = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
        computeEncoder.setBytes(&colorParams, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
        var bg = backgroundParams
        computeEncoder.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
        var dfw = DFWParams(maskWidth: 0, softness: 0, enabled: 0)
        computeEncoder.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 2)
        var isSBS: UInt32 = 0
        computeEncoder.setBytes(&isSBS, length: MemoryLayout<UInt32>.stride, index: 3)

        let w = pipelineState.threadExecutionWidth
        let h = max(1, pipelineState.maxTotalThreadsPerThreadgroup / w)
        let threadgroupSize = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: drawableTexture.width, height: drawableTexture.height, depth: 1)
        computeEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadgroupSize)
        computeEncoder.endEncoding()

        return true
    }

    private func renderSBS(splatRenderer: SplatRenderer,
                           view: MTKView,
                           drawableTexture: MTLTexture,
                           to commandBuffer: MTLCommandBuffer) throws -> Bool {
        ensureOffscreenTextures(colorFormat: view.colorPixelFormat, depthFormat: view.depthStencilPixelFormat)
        guard let leftEyeColorTexture, let rightEyeColorTexture,
              let leftEyeDepthTexture, let rightEyeDepthTexture else { return false }

        let (leftViewport, rightViewport) = sbsEyeViewports

        let renderedLeft = try splatRenderer.render(viewports: [leftViewport],
                                                    colorTexture: leftEyeColorTexture,
                                                    colorStoreAction: .store,
                                                    depthTexture: leftEyeDepthTexture,
                                                    rasterizationRateMap: nil,
                                                    renderTargetArrayLength: 0,
                                                    sortReferenceViewports: [leftViewport, rightViewport],
                                                    updateSortPose: !isPlaying,
                                                    splatStep: playbackSplatStep,
                                                    lighting: lightingParameters,
                                                    to: commandBuffer)
        let renderedRight = try splatRenderer.render(viewports: [rightViewport],
                                                     colorTexture: rightEyeColorTexture,
                                                     colorStoreAction: .store,
                                                     depthTexture: rightEyeDepthTexture,
                                                     rasterizationRateMap: nil,
                                                     renderTargetArrayLength: 0,
                                                     sortReferenceViewports: [leftViewport, rightViewport],
                                                     updateSortPose: !isPlaying,
                                                     splatStep: playbackSplatStep,
                                                     lighting: lightingParameters,
                                                     to: commandBuffer)
        guard renderedLeft, renderedRight else { return false }

        return try encodeSBSComposite(leftTexture: leftEyeColorTexture,
                                      rightTexture: rightEyeColorTexture,
                                      outTexture: drawableTexture,
                                      to: commandBuffer)
    }

    private func encodeSBSComposite(leftTexture: MTLTexture,
                                    rightTexture: MTLTexture,
                                    outTexture: MTLTexture,
                                    to commandBuffer: MTLCommandBuffer) throws -> Bool {
        let pipelineState = try sbsPipelineState()
        guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        computeEncoder.label = "SBS Composite"
        computeEncoder.setComputePipelineState(pipelineState)
        computeEncoder.setTexture(leftTexture, index: 0)
        computeEncoder.setTexture(rightTexture, index: 1)
        computeEncoder.setTexture(outTexture, index: 2)

        var colorParams = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
        computeEncoder.setBytes(&colorParams, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
        // computeSplatStereoCameras already handles swapEyes; keep shader isSwapped = 0 to avoid double-swap and preserve left/right DFW framing.
        var swapFlag: UInt32 = 0
        computeEncoder.setBytes(&swapFlag, length: MemoryLayout<UInt32>.stride, index: 1)
        var bg = backgroundParams
        computeEncoder.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 2)
        var dfw = dfwParams
        computeEncoder.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 3)

        let w = pipelineState.threadExecutionWidth
        let h = max(1, pipelineState.maxTotalThreadsPerThreadgroup / w)
        let threadgroupSize = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: outTexture.width, height: outTexture.height, depth: 1)
        computeEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadgroupSize)
        computeEncoder.endEncoding()
        return true
    }

    private func renderAnaglyph(splatRenderer: SplatRenderer,
                                view: MTKView,
                                drawableTexture: MTLTexture,
                                to commandBuffer: MTLCommandBuffer) throws -> Bool {
        ensureOffscreenTextures(colorFormat: view.colorPixelFormat, depthFormat: view.depthStencilPixelFormat)
        guard let leftEyeColorTexture, let rightEyeColorTexture,
              let leftEyeDepthTexture, let rightEyeDepthTexture else { return false }

        let (leftViewport, rightViewport) = fullSizeEyeViewports

        let renderedLeft = try splatRenderer.render(viewports: [leftViewport],
                                                    colorTexture: leftEyeColorTexture,
                                                    colorStoreAction: .store,
                                                    depthTexture: leftEyeDepthTexture,
                                                    rasterizationRateMap: nil,
                                                    renderTargetArrayLength: 0,
                                                    sortReferenceViewports: [leftViewport, rightViewport],
                                                    updateSortPose: !isPlaying,
                                                    splatStep: playbackSplatStep,
                                                    lighting: lightingParameters,
                                                    to: commandBuffer)
        let renderedRight = try splatRenderer.render(viewports: [rightViewport],
                                                     colorTexture: rightEyeColorTexture,
                                                     colorStoreAction: .store,
                                                     depthTexture: rightEyeDepthTexture,
                                                     rasterizationRateMap: nil,
                                                     renderTargetArrayLength: 0,
                                                     sortReferenceViewports: [leftViewport, rightViewport],
                                                     updateSortPose: !isPlaying,
                                                     splatStep: playbackSplatStep,
                                                     lighting: lightingParameters,
                                                     to: commandBuffer)
        guard renderedLeft, renderedRight else { return false }

        let pipelineState = try anaglyphPipelineState()
        guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        computeEncoder.label = "Anaglyph Composite"
        computeEncoder.setComputePipelineState(pipelineState)
        computeEncoder.setTexture(leftEyeColorTexture, index: 0)
        computeEncoder.setTexture(rightEyeColorTexture, index: 1)
        computeEncoder.setTexture(drawableTexture, index: 2)

        var mode = displayMode.anaglyphModeIndex
        computeEncoder.setBytes(&mode, length: MemoryLayout<UInt32>.stride, index: 0)

        var colorParams = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
        computeEncoder.setBytes(&colorParams, length: MemoryLayout<ColorGradingParams>.stride, index: 1)
        var bg = backgroundParams
        computeEncoder.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 2)
        var dfw = dfwParams
        computeEncoder.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 3)

        let w = pipelineState.threadExecutionWidth
        let h = max(1, pipelineState.maxTotalThreadsPerThreadgroup / w)
        let threadgroupSize = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: drawableTexture.width, height: drawableTexture.height, depth: 1)
        computeEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadgroupSize)
        computeEncoder.endEncoding()

        return true
    }

    private func ensureOffscreenTextures(colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) {
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }
        if offscreenTextureSize == drawableSize, leftEyeColorTexture != nil { return }

        offscreenTextureSize = drawableSize
        let width = Int(drawableSize.width)
        let height = Int(drawableSize.height)

        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorFormat,
                                                                       width: width, height: height,
                                                                       mipmapped: false)
        colorDescriptor.usage = [.renderTarget, .shaderRead]
        colorDescriptor.storageMode = .private
        leftEyeColorTexture = device.makeTexture(descriptor: colorDescriptor)
        rightEyeColorTexture = device.makeTexture(descriptor: colorDescriptor)

        if depthFormat != .invalid {
            let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: depthFormat,
                                                                           width: width, height: height,
                                                                           mipmapped: false)
            depthDescriptor.usage = [.renderTarget, .shaderRead]
            depthDescriptor.storageMode = .private
            leftEyeDepthTexture = device.makeTexture(descriptor: depthDescriptor)
            rightEyeDepthTexture = device.makeTexture(descriptor: depthDescriptor)
        }
    }

    private func copyPipelineState() throws -> MTLComputePipelineState {
        if let existing = copyComputePipelineState { return existing }
        guard let library = splatRenderer?.library ?? device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "copyComposite") else {
            throw RendererError.anaglyphShaderNotFound
        }
        let state = try device.makeComputePipelineState(function: function)
        copyComputePipelineState = state
        return state
    }

    private func anaglyphPipelineState() throws -> MTLComputePipelineState {
        if let existing = anaglyphComputePipelineState { return existing }
        guard let library = splatRenderer?.library ?? device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "anaglyphComposite") else {
            throw RendererError.anaglyphShaderNotFound
        }
        let state = try device.makeComputePipelineState(function: function)
        anaglyphComputePipelineState = state
        return state
    }

    private func lrrlPipelineState() throws -> MTLComputePipelineState {
        if let existing = lrrlComputePipelineState { return existing }
        guard let library = splatRenderer?.library ?? device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "lrrlComposite") else {
            throw RendererError.anaglyphShaderNotFound
        }
        let state = try device.makeComputePipelineState(function: function)
        lrrlComputePipelineState = state
        return state
    }

    private func sbsPipelineState() throws -> MTLComputePipelineState {
        if let existing = sbsComputePipelineState { return existing }
        guard let library = splatRenderer?.library ?? device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "sbsComposite") else {
            throw RendererError.anaglyphShaderNotFound
        }
        let state = try device.makeComputePipelineState(function: function)
        sbsComputePipelineState = state
        return state
    }

    private func renderLRRL(splatRenderer: SplatRenderer,
                            view: MTKView,
                            drawableTexture: MTLTexture,
                            to commandBuffer: MTLCommandBuffer) throws -> Bool {
        ensureOffscreenTextures(colorFormat: view.colorPixelFormat, depthFormat: view.depthStencilPixelFormat)
        guard let leftEyeColorTexture, let rightEyeColorTexture,
              let leftEyeDepthTexture, let rightEyeDepthTexture else { return false }

        let (leftViewport, rightViewport) = fullSizeEyeViewports

        let renderedLeft = try splatRenderer.render(viewports: [leftViewport],
                                                    colorTexture: leftEyeColorTexture,
                                                    colorStoreAction: .store,
                                                    depthTexture: leftEyeDepthTexture,
                                                    rasterizationRateMap: nil,
                                                    renderTargetArrayLength: 0,
                                                    sortReferenceViewports: [leftViewport, rightViewport],
                                                    updateSortPose: !isPlaying,
                                                    splatStep: playbackSplatStep,
                                                    lighting: lightingParameters,
                                                    to: commandBuffer)
        let renderedRight = try splatRenderer.render(viewports: [rightViewport],
                                                     colorTexture: rightEyeColorTexture,
                                                     colorStoreAction: .store,
                                                     depthTexture: rightEyeDepthTexture,
                                                     rasterizationRateMap: nil,
                                                     renderTargetArrayLength: 0,
                                                     sortReferenceViewports: [leftViewport, rightViewport],
                                                     updateSortPose: !isPlaying,
                                                     splatStep: playbackSplatStep,
                                                     lighting: lightingParameters,
                                                     to: commandBuffer)
        guard renderedLeft, renderedRight else { return false }

        let pipelineState = try lrrlPipelineState()
        guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        computeEncoder.label = "LR/RL Composite"
        computeEncoder.setComputePipelineState(pipelineState)
        computeEncoder.setTexture(leftEyeColorTexture, index: 0)
        computeEncoder.setTexture(rightEyeColorTexture, index: 1)
        computeEncoder.setTexture(drawableTexture, index: 2)

        var uniforms = LRRLUniforms(
            borderColor: parseColorHex(stereoBorderColor),
            borderSize: stereoBorderSize,
            isSwapped: swapEyes ? 1 : 0,
            brightness: brightness,
            contrast: contrast,
            restoreBlackPoint: restoreBlackPoint
        )
        computeEncoder.setBytes(&uniforms, length: MemoryLayout<LRRLUniforms>.stride, index: 0)
        var bg = backgroundParams
        computeEncoder.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
        var dfw = dfwParams
        computeEncoder.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 2)

        let w = pipelineState.threadExecutionWidth
        let h = max(1, pipelineState.maxTotalThreadsPerThreadgroup / w)
        let threadgroupSize = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: drawableTexture.width, height: drawableTexture.height, depth: 1)
        computeEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadgroupSize)
        computeEncoder.endEncoding()

        return true
    }

    private func parseColorHex(_ hex: String) -> SIMD4<Float> {
        var cleanHex = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleanHex.hasPrefix("#") { cleanHex.removeFirst() }
        var rgbValue: UInt64 = 0
        guard Scanner(string: cleanHex).scanHexInt64(&rgbValue) else {
            return SIMD4<Float>(0, 0, 0, 1)
        }
        if cleanHex.count == 6 {
            return SIMD4<Float>(
                Float((rgbValue & 0xFF0000) >> 16) / 255.0,
                Float((rgbValue & 0x00FF00) >> 8) / 255.0,
                Float(rgbValue & 0x0000FF) / 255.0,
                1.0
            )
        } else if cleanHex.count == 8 {
            return SIMD4<Float>(
                Float((rgbValue & 0xFF000000) >> 24) / 255.0,
                Float((rgbValue & 0x00FF0000) >> 16) / 255.0,
                Float((rgbValue & 0x0000FF00) >> 8) / 255.0,
                Float(rgbValue & 0x000000FF) / 255.0
            )
        }
        return SIMD4<Float>(0, 0, 0, 1)
    }

    private func interlacedPipelineState() throws -> MTLComputePipelineState {
        if let existing = interlacedComputePipelineState { return existing }
        guard let library = splatRenderer?.library ?? device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "interlacedComposite") else {
            throw RendererError.anaglyphShaderNotFound
        }
        let state = try device.makeComputePipelineState(function: function)
        interlacedComputePipelineState = state
        return state
    }

    private func renderInterlaced(splatRenderer: SplatRenderer,
                                  view: MTKView,
                                  drawableTexture: MTLTexture,
                                  to commandBuffer: MTLCommandBuffer) throws -> Bool {
        ensureOffscreenTextures(colorFormat: view.colorPixelFormat, depthFormat: view.depthStencilPixelFormat)
        guard let leftEyeColorTexture, let rightEyeColorTexture,
              let leftEyeDepthTexture, let rightEyeDepthTexture else { return false }

        let (leftViewport, rightViewport) = fullSizeEyeViewports

        let renderedLeft = try splatRenderer.render(viewports: [leftViewport],
                                                    colorTexture: leftEyeColorTexture,
                                                    colorStoreAction: .store,
                                                    depthTexture: leftEyeDepthTexture,
                                                    rasterizationRateMap: nil,
                                                    renderTargetArrayLength: 0,
                                                    sortReferenceViewports: [leftViewport, rightViewport],
                                                    updateSortPose: !isPlaying,
                                                    splatStep: playbackSplatStep,
                                                    lighting: lightingParameters,
                                                    to: commandBuffer)
        let renderedRight = try splatRenderer.render(viewports: [rightViewport],
                                                     colorTexture: rightEyeColorTexture,
                                                     colorStoreAction: .store,
                                                     depthTexture: rightEyeDepthTexture,
                                                     rasterizationRateMap: nil,
                                                     renderTargetArrayLength: 0,
                                                     sortReferenceViewports: [leftViewport, rightViewport],
                                                     updateSortPose: !isPlaying,
                                                     splatStep: playbackSplatStep,
                                                     lighting: lightingParameters,
                                                     to: commandBuffer)
        guard renderedLeft, renderedRight else { return false }

        let pipelineState = try interlacedPipelineState()
        guard let computeEncoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        computeEncoder.label = "Interlaced Composite"
        computeEncoder.setComputePipelineState(pipelineState)
        computeEncoder.setTexture(leftEyeColorTexture, index: 0)
        computeEncoder.setTexture(rightEyeColorTexture, index: 1)
        computeEncoder.setTexture(drawableTexture, index: 2)

        var colorParams = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
        computeEncoder.setBytes(&colorParams, length: MemoryLayout<ColorGradingParams>.stride, index: 0)

        var yOffset = screenYOffset
        computeEncoder.setBytes(&yOffset, length: MemoryLayout<UInt32>.stride, index: 1)

        var bg = backgroundParams
        computeEncoder.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 2)
        var dfw = dfwParams
        computeEncoder.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 3)

        let w = pipelineState.threadExecutionWidth
        let h = max(1, pipelineState.maxTotalThreadsPerThreadgroup / w)
        let threadgroupSize = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: drawableTexture.width, height: drawableTexture.height, depth: 1)
        computeEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadgroupSize)
        computeEncoder.endEncoding()

        return true
    }

    // MARK: - Snapshot & Offline Export Rendering

    private var exportTextureSize: CGSize = .zero
    private var exportOutputTexture: MTLTexture?
    private var exportLeftColorTexture: MTLTexture?
    private var exportRightColorTexture: MTLTexture?
    private var exportLeftDepthTexture: MTLTexture?
    private var exportRightDepthTexture: MTLTexture?
    private var exportLeftGradedTexture: MTLTexture?
    private var exportRightGradedTexture: MTLTexture?

    private func ensureExportTextures(width: Int, height: Int, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) {
        let size = CGSize(width: width, height: height)
        if exportTextureSize == size, exportOutputTexture != nil { return }
        exportTextureSize = size

        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorFormat, width: width, height: height, mipmapped: false)
        colorDesc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        colorDesc.storageMode = .shared
        exportOutputTexture = device.makeTexture(descriptor: colorDesc)

        let offscreenDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorFormat, width: width, height: height, mipmapped: false)
        offscreenDesc.usage = [.renderTarget, .shaderRead]
        offscreenDesc.storageMode = .shared
        exportLeftColorTexture = device.makeTexture(descriptor: offscreenDesc)
        exportRightColorTexture = device.makeTexture(descriptor: offscreenDesc)

        let gradedDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorFormat, width: width, height: height, mipmapped: false)
        gradedDesc.usage = [.shaderRead, .shaderWrite]
        gradedDesc.storageMode = .shared
        exportLeftGradedTexture = device.makeTexture(descriptor: gradedDesc)
        exportRightGradedTexture = device.makeTexture(descriptor: gradedDesc)

        if depthFormat != .invalid {
            let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: depthFormat, width: width, height: height, mipmapped: false)
            depthDesc.usage = [.renderTarget]
            depthDesc.storageMode = .private
            exportLeftDepthTexture = device.makeTexture(descriptor: depthDesc)
            exportRightDepthTexture = device.makeTexture(descriptor: depthDesc)
        }
    }

    public func renderSnapshot(targetSize: CGSize? = nil,
                               isSpatial: Bool = false,
                               force2D: Bool = false,
                               updateSortPose: Bool = true) -> (image: NSImage?, leftEye: NSImage?, rightEye: NSImage?) {
        guard let splatRenderer else { return (nil, nil, nil) }
        let size = targetSize ?? (drawableSize.width > 0 ? drawableSize : CGSize(width: 1920, height: 1080))
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else { return (nil, nil, nil) }

        ensureExportTextures(width: width, height: height,
                             colorFormat: metalKitView.colorPixelFormat,
                             depthFormat: metalKitView.depthStencilPixelFormat)
        guard let outTex = exportOutputTexture,
              let leftTex = exportLeftColorTexture,
              let rightTex = exportRightColorTexture,
              let leftDepth = exportLeftDepthTexture,
              let rightDepth = exportRightDepthTexture else { return (nil, nil, nil) }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return (nil, nil, nil) }

        do {
            if isSpatial {
                let (leftViewport, rightViewport) = makeFullEyeViewports(for: size)
                _ = try splatRenderer.render(viewports: [leftViewport],
                                             colorTexture: leftTex,
                                             colorStoreAction: .store,
                                             depthTexture: leftDepth,
                                             rasterizationRateMap: nil,
                                             renderTargetArrayLength: 0,
                                             accessTimeout: 1.0,
                                             sortTimeout: 1.0,
                                             sortReferenceViewports: [leftViewport, rightViewport],
                                             updateSortPose: updateSortPose,
                                             lighting: lightingParameters,
                                             to: commandBuffer)
                _ = try splatRenderer.render(viewports: [rightViewport],
                                             colorTexture: rightTex,
                                             colorStoreAction: .store,
                                             depthTexture: rightDepth,
                                             rasterizationRateMap: nil,
                                             renderTargetArrayLength: 0,
                                             accessTimeout: 1.0,
                                             sortTimeout: 1.0,
                                             sortReferenceViewports: [leftViewport, rightViewport],
                                             updateSortPose: updateSortPose,
                                             lighting: lightingParameters,
                                             to: commandBuffer)

                let copyState = try copyPipelineState()
                if let enc = commandBuffer.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(copyState)
                    var cp = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
                    var bg = backgroundParams
                    var dfwDisabled = DFWParams(maskWidth: 0, softness: 0, enabled: 0)
                    var isSBSDisabled: UInt32 = 0
                    let w = copyState.threadExecutionWidth
                    let h = max(1, copyState.maxTotalThreadsPerThreadgroup / w)

                    if let leftGraded = exportLeftGradedTexture {
                        enc.setTexture(leftTex, index: 0)
                        enc.setTexture(leftGraded, index: 1)
                        enc.setBytes(&cp, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
                        enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
                        enc.setBytes(&dfwDisabled, length: MemoryLayout<DFWParams>.stride, index: 2)
                        enc.setBytes(&isSBSDisabled, length: MemoryLayout<UInt32>.stride, index: 3)
                        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    }

                    if let rightGraded = exportRightGradedTexture {
                        enc.setTexture(rightTex, index: 0)
                        enc.setTexture(rightGraded, index: 1)
                        enc.setBytes(&cp, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
                        enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
                        enc.setBytes(&dfwDisabled, length: MemoryLayout<DFWParams>.stride, index: 2)
                        enc.setBytes(&isSBSDisabled, length: MemoryLayout<UInt32>.stride, index: 3)
                        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    }
                    enc.endEncoding()
                }

                commandBuffer.commit()
                commandBuffer.waitUntilCompleted()

                let lImg = exportLeftGradedTexture?.makeNSImage() ?? leftTex.makeNSImage()
                let rImg = exportRightGradedTexture?.makeNSImage() ?? rightTex.makeNSImage()
                return (lImg, lImg, rImg)
            }

            let effectiveMode = force2D ? MetalDisplayMode.twoD : displayMode
            switch effectiveMode {
            case .twoD:
                let (leftViewport, _) = makeFullEyeViewports(for: size)
                _ = try splatRenderer.render(viewports: [leftViewport],
                                             colorTexture: leftTex,
                                             colorStoreAction: .store,
                                             depthTexture: leftDepth,
                                             rasterizationRateMap: nil,
                                             renderTargetArrayLength: 0,
                                             accessTimeout: 1.0,
                                             sortTimeout: 1.0,
                                             updateSortPose: updateSortPose,
                                             lighting: lightingParameters,
                                             to: commandBuffer)
                let copyState = try copyPipelineState()
                if let enc = commandBuffer.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(copyState)
                    enc.setTexture(leftTex, index: 0)
                    enc.setTexture(outTex, index: 1)
                    var cp = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
                    enc.setBytes(&cp, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
                    var bg = backgroundParams
                    enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
                    var dfwDisabled = DFWParams(maskWidth: 0, softness: 0, enabled: 0)
                    enc.setBytes(&dfwDisabled, length: MemoryLayout<DFWParams>.stride, index: 2)
                    var isSBSDisabled: UInt32 = 0
                    enc.setBytes(&isSBSDisabled, length: MemoryLayout<UInt32>.stride, index: 3)
                    let w = copyState.threadExecutionWidth
                    let h = max(1, copyState.maxTotalThreadsPerThreadgroup / w)
                    enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    enc.endEncoding()
                }

            case .sbs:
                let (leftViewport, rightViewport) = makeSBSEyeViewports(for: size)
                _ = try splatRenderer.render(viewports: [leftViewport],
                                             colorTexture: leftTex,
                                             colorStoreAction: .store,
                                             depthTexture: leftDepth,
                                             rasterizationRateMap: nil,
                                             renderTargetArrayLength: 0,
                                             accessTimeout: 1.0,
                                             sortTimeout: 1.0,
                                             sortReferenceViewports: [leftViewport, rightViewport],
                                             updateSortPose: updateSortPose,
                                             lighting: lightingParameters,
                                             to: commandBuffer)
                _ = try splatRenderer.render(viewports: [rightViewport],
                                             colorTexture: rightTex,
                                             colorStoreAction: .store,
                                             depthTexture: rightDepth,
                                             rasterizationRateMap: nil,
                                             renderTargetArrayLength: 0,
                                             accessTimeout: 1.0,
                                             sortTimeout: 1.0,
                                             sortReferenceViewports: [leftViewport, rightViewport],
                                             updateSortPose: updateSortPose,
                                             lighting: lightingParameters,
                                             to: commandBuffer)
                _ = try encodeSBSComposite(leftTexture: leftTex,
                                           rightTexture: rightTex,
                                           outTexture: outTex,
                                           to: commandBuffer)

            case .lrrl:
                let (leftViewport, rightViewport) = makeFullEyeViewports(for: size)
                _ = try splatRenderer.render(viewports: [leftViewport], colorTexture: leftTex, colorStoreAction: .store, depthTexture: leftDepth, rasterizationRateMap: nil, renderTargetArrayLength: 0, accessTimeout: 1.0, sortTimeout: 1.0, sortReferenceViewports: [leftViewport, rightViewport], updateSortPose: updateSortPose, lighting: lightingParameters, to: commandBuffer)
                _ = try splatRenderer.render(viewports: [rightViewport], colorTexture: rightTex, colorStoreAction: .store, depthTexture: rightDepth, rasterizationRateMap: nil, renderTargetArrayLength: 0, accessTimeout: 1.0, sortTimeout: 1.0, sortReferenceViewports: [leftViewport, rightViewport], updateSortPose: updateSortPose, lighting: lightingParameters, to: commandBuffer)
                let lrrlState = try lrrlPipelineState()
                if let enc = commandBuffer.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(lrrlState)
                    enc.setTexture(leftTex, index: 0)
                    enc.setTexture(rightTex, index: 1)
                    enc.setTexture(outTex, index: 2)
                    var unif = LRRLUniforms(borderColor: parseColorHex(stereoBorderColor), borderSize: stereoBorderSize, isSwapped: swapEyes ? 1 : 0, brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
                    enc.setBytes(&unif, length: MemoryLayout<LRRLUniforms>.stride, index: 0)
                    var bg = backgroundParams
                    enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
                    var dfw = dfwParams
                    enc.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 2)
                    let w = lrrlState.threadExecutionWidth
                    let h = max(1, lrrlState.maxTotalThreadsPerThreadgroup / w)
                    enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    enc.endEncoding()
                }

            case .interlaced:
                let (leftViewport, rightViewport) = makeFullEyeViewports(for: size)
                _ = try splatRenderer.render(viewports: [leftViewport], colorTexture: leftTex, colorStoreAction: .store, depthTexture: leftDepth, rasterizationRateMap: nil, renderTargetArrayLength: 0, accessTimeout: 1.0, sortTimeout: 1.0, sortReferenceViewports: [leftViewport, rightViewport], updateSortPose: updateSortPose, lighting: lightingParameters, to: commandBuffer)
                _ = try splatRenderer.render(viewports: [rightViewport], colorTexture: rightTex, colorStoreAction: .store, depthTexture: rightDepth, rasterizationRateMap: nil, renderTargetArrayLength: 0, accessTimeout: 1.0, sortTimeout: 1.0, sortReferenceViewports: [leftViewport, rightViewport], updateSortPose: updateSortPose, lighting: lightingParameters, to: commandBuffer)
                let intlState = try interlacedPipelineState()
                if let enc = commandBuffer.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(intlState)
                    enc.setTexture(leftTex, index: 0)
                    enc.setTexture(rightTex, index: 1)
                    enc.setTexture(outTex, index: 2)
                    var cp = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
                    enc.setBytes(&cp, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
                    var yOff: UInt32 = 0 // In offline export file, top line is line 0
                    enc.setBytes(&yOff, length: MemoryLayout<UInt32>.stride, index: 1)
                    var bg = backgroundParams
                    enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 2)
                    var dfw = dfwParams
                    enc.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 3)
                    let w = intlState.threadExecutionWidth
                    let h = max(1, intlState.maxTotalThreadsPerThreadgroup / w)
                    enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    enc.endEncoding()
                }

            case .grayAnaglyph, .colorAnaglyph, .duboisAnaglyph:
                let (leftViewport, rightViewport) = makeFullEyeViewports(for: size)
                _ = try splatRenderer.render(viewports: [leftViewport], colorTexture: leftTex, colorStoreAction: .store, depthTexture: leftDepth, rasterizationRateMap: nil, renderTargetArrayLength: 0, accessTimeout: 1.0, sortTimeout: 1.0, sortReferenceViewports: [leftViewport, rightViewport], updateSortPose: updateSortPose, lighting: lightingParameters, to: commandBuffer)
                _ = try splatRenderer.render(viewports: [rightViewport], colorTexture: rightTex, colorStoreAction: .store, depthTexture: rightDepth, rasterizationRateMap: nil, renderTargetArrayLength: 0, accessTimeout: 1.0, sortTimeout: 1.0, sortReferenceViewports: [leftViewport, rightViewport], updateSortPose: updateSortPose, lighting: lightingParameters, to: commandBuffer)
                let anaState = try anaglyphPipelineState()
                if let enc = commandBuffer.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(anaState)
                    enc.setTexture(leftTex, index: 0)
                    enc.setTexture(rightTex, index: 1)
                    enc.setTexture(outTex, index: 2)
                    var mode = displayMode.anaglyphModeIndex
                    enc.setBytes(&mode, length: MemoryLayout<UInt32>.stride, index: 0)
                    var cp = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
                    enc.setBytes(&cp, length: MemoryLayout<ColorGradingParams>.stride, index: 1)
                    var bg = backgroundParams
                    enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 2)
                    var dfw = dfwParams
                    enc.setBytes(&dfw, length: MemoryLayout<DFWParams>.stride, index: 3)
                    let w = anaState.threadExecutionWidth
                    let h = max(1, anaState.maxTotalThreadsPerThreadgroup / w)
                    enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    enc.endEncoding()
                }
            }
        } catch {
            print("[MetalSceneRenderer] Snapshot render error: \(error)")
            return (nil, nil, nil)
        }

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let mainImg = outTex.makeNSImage()
        let lImg = leftTex.makeNSImage()
        let rImg = rightTex.makeNSImage()
        return (mainImg, lImg, rImg)
    }

    /// Renders a single-eye color image and matching normalized grayscale depth map for Portrait Photo (HEIC) export.
    /// Uses a pure center camera (shearX = 0, no stereo eye offset) matching WebGL gaus3d.html GetPortraitImageDataURLs behavior.
    public func renderPortraitSnapshot(targetSize: CGSize? = nil) -> (color: NSImage?, depth: NSImage?) {
        guard let splatRenderer else { return (nil, nil) }
        let size = targetSize ?? CGSize(width: 4032, height: 3024)
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else { return (nil, nil) }

        ensureExportTextures(width: width, height: height,
                             colorFormat: metalKitView.colorPixelFormat,
                             depthFormat: metalKitView.depthStencilPixelFormat)
        guard let leftTex = exportLeftColorTexture,
              let rightTex = exportRightColorTexture,
              let leftDepth = exportLeftDepthTexture,
              let rightDepth = exportRightDepthTexture,
              let gradedTex = exportLeftGradedTexture else { return (nil, nil) }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return (nil, nil) }

        let aspect = Float(size.width / max(1.0, size.height))

        // Pure center view and symmetric projection matrix (shearX = 0) matching WebGL activeCamera
        let (eye, tgt, up, _, _) = baseCameraVectors
        let viewMatrix: matrix_float4x4
        if customCameraPosition != nil {
            viewMatrix = matrix_look_at(eye: eye, target: tgt, up: up) * modelMatrix
        } else {
            let rotationMatrix = matrix4x4_rotation(radians: Float(pitch.radians), axis: SIMD3<Float>(1, 0, 0))
                * matrix4x4_rotation(radians: Float(yaw.radians), axis: MetalSceneConstants.rotationAxis)
            let translationMatrix = matrix4x4_translation(panX, panY, -distance)
            viewMatrix = translationMatrix * rotationMatrix * sharpUpCalibration * modelMatrix
        }

        let projectionMatrix = matrix_perspective_right_hand(
            fovyRadians: Float(fovy.radians),
            aspectRatio: aspect,
            nearZ: 0.1,
            farZ: MetalSceneConstants.farZ,
            shearX: 0
        )

        let dist = max(0.1, length(tgt - eye))
        let depthRange = max(1.0, dist * 0.8)
        let depthNear = max(0.1, dist - depthRange)
        let depthFar = dist + depthRange

        let viewport = SplatRenderer.ViewportDescriptor(
            viewport: MTLViewport(originX: 0, originY: 0, width: size.width, height: size.height, znear: 0, zfar: 1),
            projectionMatrix: projectionMatrix,
            viewMatrix: viewMatrix,
            screenSize: SIMD2(x: width, y: height)
        )

        do {
            // 1. Color pass with lighting
            _ = try splatRenderer.render(viewports: [viewport],
                                         colorTexture: leftTex,
                                         colorStoreAction: .store,
                                         depthTexture: leftDepth,
                                         rasterizationRateMap: nil,
                                         renderTargetArrayLength: 0,
                                         accessTimeout: 1.0,
                                         sortTimeout: 1.0,
                                         lighting: lightingParameters,
                                         depthParameters: nil,
                                         to: commandBuffer)

            // Apply color grading to color pass
            let copyState = try copyPipelineState()
            if let enc = commandBuffer.makeComputeCommandEncoder() {
                enc.setComputePipelineState(copyState)
                enc.setTexture(leftTex, index: 0)
                enc.setTexture(gradedTex, index: 1)
                var cp = ColorGradingParams(brightness: brightness, contrast: contrast, restoreBlackPoint: restoreBlackPoint)
                enc.setBytes(&cp, length: MemoryLayout<ColorGradingParams>.stride, index: 0)
                var bg = backgroundParams
                enc.setBytes(&bg, length: MemoryLayout<BackgroundParams>.stride, index: 1)
                var dfwDisabled = DFWParams(maskWidth: 0, softness: 0, enabled: 0)
                enc.setBytes(&dfwDisabled, length: MemoryLayout<DFWParams>.stride, index: 2)
                var isSBSDisabled: UInt32 = 0
                enc.setBytes(&isSBSDisabled, length: MemoryLayout<UInt32>.stride, index: 3)
                let w = copyState.threadExecutionWidth
                let h = max(1, copyState.maxTotalThreadsPerThreadgroup / w)
                enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                enc.endEncoding()
            }

            // 2. Depth pass (grayscale normalized disparity [1.0 near, 0.0 far], clear color black)
            _ = try splatRenderer.render(viewports: [viewport],
                                         colorTexture: rightTex,
                                         colorStoreAction: .store,
                                         depthTexture: rightDepth,
                                         rasterizationRateMap: nil,
                                         renderTargetArrayLength: 0,
                                         accessTimeout: 1.0,
                                         sortTimeout: 1.0,
                                         lighting: nil,
                                         depthParameters: SplatRenderer.DepthModeParameters(near: depthNear, far: depthFar),
                                         to: commandBuffer)
        } catch {
            print("[MetalSceneRenderer] Portrait Snapshot render error: \(error)")
            return (nil, nil)
        }

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let colorImg = gradedTex.makeNSImage() ?? leftTex.makeNSImage()
        let depthImg = rightTex.makeNSImage()
        return (colorImg, depthImg)
    }

    // MARK: - Point-and-Click Pivot (Click Depth Eyedropper)

    /// クリックされたビュー座標 (viewPoint) における被写体深度をサンプリングし、
    /// その被写体を回転軸とするための最適なスイング支点 (swingPivot: -1.0 ... 1.0) を算出
    public func samplePivotAt(viewPoint: CGPoint, viewSize: CGSize) -> Float? {
        guard let pos = customCameraPosition, let tgt = customCameraTarget else { return nil }
        guard viewSize.width > 0 && viewSize.height > 0 else { return nil }

        // 表示モードに応じた正規化座標と参照深度テクスチャの選択
        let normX: Float
        let normY: Float = Float((viewSize.height - viewPoint.y) / viewSize.height) // Cocoa下原点からMetal上原点へ反転
        let depthTex: MTLTexture?

        if displayMode == .sbs {
            let halfW = viewSize.width * 0.5
            if viewPoint.x < halfW {
                // 左目側
                normX = Float(viewPoint.x / halfW)
                depthTex = leftEyeDepthTexture
            } else {
                // 右目側
                normX = Float((viewPoint.x - halfW) / halfW)
                depthTex = rightEyeDepthTexture ?? leftEyeDepthTexture
            }
        } else {
            normX = Float(viewPoint.x / viewSize.width)
            depthTex = leftEyeDepthTexture
        }

        guard let depthTex else { return nil }
        let texW = depthTex.width
        let texH = depthTex.height
        guard texW > 0, texH > 0 else { return nil }

        guard normX >= 0.0 && normX <= 1.0 && normY >= 0.0 && normY <= 1.0 else { return nil }

        let targetPixelX = max(0, min(texW - 1, Int(normX * Float(texW))))
        let targetPixelY = max(0, min(texH - 1, Int(normY * Float(texH))))

        // クリック位置を中心に 5x5 近傍（sampleRadius = 2）の深度をまとめて GPU から shared buffer へ転送
        let sampleRadius = 2
        let sampleSize = sampleRadius * 2 + 1
        let originX = max(0, min(texW - sampleSize, targetPixelX - sampleRadius))
        let originY = max(0, min(texH - sampleSize, targetPixelY - sampleRadius))
        let bytesPerRow = sampleSize * MemoryLayout<Float>.size
        let totalBytes = bytesPerRow * sampleSize

        guard let sharedBuffer = device.makeBuffer(length: totalBytes, options: .storageModeShared),
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let blitEnc = cmdBuf.makeBlitCommandEncoder() else {
            return nil
        }

        blitEnc.copy(from: depthTex,
                     sourceSlice: 0,
                     sourceLevel: 0,
                     sourceOrigin: MTLOrigin(x: originX, y: originY, z: 0),
                     sourceSize: MTLSize(width: sampleSize, height: sampleSize, depth: 1),
                     to: sharedBuffer,
                     destinationOffset: 0,
                     destinationBytesPerRow: bytesPerRow,
                     destinationBytesPerImage: totalBytes)
        blitEnc.endEncoding()
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let rawFloats = sharedBuffer.contents().bindMemory(to: Float.self, capacity: sampleSize * sampleSize)

        // 中心ピクセルを優先しつつ、有効な深度（> 0.0001 かつ < 0.9999）を探す
        let centerIdx = sampleRadius * sampleSize + sampleRadius
        let centerZ = rawFloats[centerIdx]
        var selectedZ: Float? = nil

        if centerZ > 0.0001 && centerZ < 0.9999 {
            selectedZ = centerZ
        } else {
            // 中心が虚空（背景や微細な隙間）の場合、近傍から中心に近い有効深度を探索
            var bestDistSq: Float = .infinity
            for ry in 0..<sampleSize {
                for rx in 0..<sampleSize {
                    let val = rawFloats[ry * sampleSize + rx]
                    if val > 0.0001 && val < 0.9999 {
                        let dx = Float(rx - sampleRadius)
                        let dy = Float(ry - sampleRadius)
                        let distSq = dx * dx + dy * dy
                        if distSq < bestDistSq {
                            bestDistSq = distSq
                            selectedZ = val
                        }
                    }
                }
            }
        }

        guard let validZ = selectedZ else { return nil }

        // Metal 深度プロジェクション逆算式:
        // zNDC ∈ [0, 1]
        // distanceToCamera = (nearZ * farZ) / (farZ - zNDC * (farZ - nearZ))
        let nearZ: Float = 0.1
        let farZ: Float = MetalSceneConstants.farZ
        let denom = farZ - validZ * (farZ - nearZ)
        guard denom > 0.00001 else { return nil }
        let distanceToCamera = (nearZ * farZ) / denom

        // ターゲット距離からの前後オフセット
        let camDist = simd_distance(pos, tgt)
        let deltaDist = distanceToCamera - camDist

        // スイングピボット幾何学逆関数 (Inverse Mapping)
        let s: Float
        if deltaDist < 0.0 {
            // 手前側: deltaDist = s * 0.8 * camDist (s < 0)
            let rawS = deltaDist / (0.8 * max(0.1, camDist))
            s = max(-1.0, min(0.0, rawS))
        } else {
            // 奥側: deltaDist = pow(s, 1.5) * camDist * 20.0 (s >= 0)
            let ratio = deltaDist / (20.0 * max(0.1, camDist))
            let rawS = powf(max(0.0, ratio), 1.0 / 1.5)
            s = max(0.0, min(1.0, rawS))
        }

        return roundf(s * 100.0) / 100.0
    }
}

extension MTLTexture {
    func makeCGImage() -> CGImage? {
        let w = self.width
        let h = self.height
        let rowBytes = w * 4
        let totalBytes = rowBytes * h
        let mutableData = NSMutableData(length: totalBytes)!
        let region = MTLRegionMake2D(0, 0, w, h)
        self.getBytes(mutableData.mutableBytes, bytesPerRow: rowBytes, from: region, mipmapLevel: 0)

        guard let provider = CGDataProvider(data: mutableData as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        // Try premultipliedFirst (standard for BGRA)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if let cgImage = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) {
            return cgImage
        }

        // Fallback: noneSkipFirst
        let fallbackInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: fallbackInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    func makeNSImage() -> NSImage? {
        guard let cg = makeCGImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }
}

extension CGImage {
    func jpegData(compressionQuality: CGFloat = 0.8) -> Data? {
        let data = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) {
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: compressionQuality
            ]
            CGImageDestinationAddImage(destination, self, options as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return data as Data
            }
        }
        // Fallback using NSBitmapImageRep
        let rep = NSBitmapImageRep(cgImage: self)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}

private struct ColorGradingParams {
    var brightness: Float
    var contrast: Float
    var restoreBlackPoint: Float
    var padding: Float = 0.0
}

private struct BackgroundParams {
    var topColor: SIMD4<Float>
    var bottomColor: SIMD4<Float>
    var bgMode: UInt32 // 0 = Solid, 1 = Gradient
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

private struct LRRLUniforms {
    var borderColor: SIMD4<Float>
    var borderSize: Float
    var isSwapped: UInt32
    var brightness: Float
    var contrast: Float
    var restoreBlackPoint: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

private struct DFWParams {
    var maskWidth: Float
    var softness: Float
    var enabled: UInt32
    var pad0: Float = 0
}
