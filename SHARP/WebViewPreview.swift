import SwiftUI
import StereoStudioCore
import WebKit
import AppKit
import UniformTypeIdentifiers

// MARK: - ドロップ対応 WKWebView サブクラス
class DroppableWebView: WKWebView {
    var onURLDropped: ((URL) -> Void)?
    var onInteractionChanged: ((Bool) -> Void)?
    var onDragInteractionChanged: ((Bool, Bool) -> Void)?  // (isInteracting, isDragging)
    var onZoomInteractionEnded: (() -> Void)?
    var isTimelineVisible: Bool = false
    var isDropEnabled: Bool = true {
        didSet {
            if isDropEnabled {
                registerForDraggedTypes([.fileURL, .URL])
            } else {
                unregisterDraggedTypes()
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isDropEnabled else { return [] }
        let valid = hasValidFile(in: sender)
        return valid ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isDropEnabled else { return [] }
        return hasValidFile(in: sender) ? .copy : []
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isDropEnabled else { return false }
        return hasValidFile(in: sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isDropEnabled else { return false }
        let pb = sender.draggingPasteboard
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] else {
            return false
        }
        if let url = urls.first {
            onURLDropped?(url)
            return true
        }
        return false
    }

    private func hasValidFile(in sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        return pb.canReadObject(forClasses: [NSURL.self], options: nil)
    }

    // MARK: - Mouse Interaction
    private var interactionTimer: Timer?

    private func resetInteractionTimer() {
        interactionTimer?.invalidate()
        onInteractionChanged?(true)
        interactionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            self?.onInteractionChanged?(false)
            self?.onZoomInteractionEnded?()
            self?.interactionTimer = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        onInteractionChanged?(true)
        onDragInteractionChanged?(true, false)  // 操作開始、まだ移動なし
        let pt = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.shift) {
            evaluateJavaScript("if (typeof ModelPositionDragFromNative === 'function') { ModelPositionDragFromNative(\(pt.x), \(pt.y), 0) }")
        } else {
            evaluateJavaScript("if (typeof PanmoveFromNative === 'function') { PanmoveFromNative(\(pt.x), \(pt.y), 0) }")
        }
    }
    
    override func mouseDragged(with event: NSEvent) {
        onInteractionChanged?(true)
        onDragInteractionChanged?(true, true)  // 実際に移動あり
        let pt = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.shift) {
            evaluateJavaScript("if (typeof ModelPositionDragFromNative === 'function') { ModelPositionDragFromNative(\(pt.x), \(pt.y), 1) }")
        } else {
            evaluateJavaScript("if (typeof PanmoveFromNative === 'function') { PanmoveFromNative(\(pt.x), \(pt.y), 1) }")
        }
    }
    
    override func mouseUp(with event: NSEvent) {
        onInteractionChanged?(false)
        onDragInteractionChanged?(false, false)  // 操作終了
        evaluateJavaScript("if (typeof LightDragFromNative === 'function') { LightDragFromNative(0, 0, 2) }")
        evaluateJavaScript("if (typeof ModelPositionDragFromNative === 'function') { ModelPositionDragFromNative(0, 0, 2) }")
    }
    
    override func rightMouseDown(with event: NSEvent) {
        onInteractionChanged?(true)
        onDragInteractionChanged?(true, false)  // 操作開始、まだ移動なし
        let pt = convert(event.locationInWindow, from: nil)
        evaluateJavaScript("if (typeof Panmove2FromNative === 'function') { Panmove2FromNative(\(pt.x), \(pt.y), 0) }")
    }
    
    override func rightMouseDragged(with event: NSEvent) {
        onInteractionChanged?(true)
        onDragInteractionChanged?(true, true)  // 実際に移動あり
        let pt = convert(event.locationInWindow, from: nil)
        evaluateJavaScript("if (typeof Panmove2FromNative === 'function') { Panmove2FromNative(\(pt.x), \(pt.y), 1) }")
    }

    override func rightMouseUp(with event: NSEvent) {
        onInteractionChanged?(false)
        onDragInteractionChanged?(false, false)  // 操作終了
    }
    
    override func scrollWheel(with event: NSEvent) {
        if isTimelineVisible {
            let pt = convert(event.locationInWindow, from: nil)
            if pt.y <= 110 {
                super.scrollWheel(with: event)
                return
            }
        }
        resetInteractionTimer()
        if event.modifierFlags.contains(.option) {
            evaluateJavaScript("if (typeof ModelScalePinchFromNative === 'function') { ModelScalePinchFromNative(\(-event.deltaY)) }")
        } else if event.modifierFlags.contains(.shift) {
            evaluateJavaScript("if (typeof ModelPositionPinchFromNative === 'function') { ModelPositionPinchFromNative(\(-event.deltaY)) }")
        } else {
            evaluateJavaScript("if (typeof PinchFromNative === 'function') { PinchFromNative(\(-event.deltaY), 0, 1) }")
        }
    }
    
    override func magnify(with event: NSEvent) {
        if isTimelineVisible {
            let pt = convert(event.locationInWindow, from: nil)
            if pt.y <= 110 {
                super.magnify(with: event)
                return
            }
        }
        resetInteractionTimer()
        if event.modifierFlags.contains(.option) {
            evaluateJavaScript("if (typeof ModelScalePinchFromNative === 'function') { ModelScalePinchFromNative(\(event.magnification * 10)) }")
        } else if event.modifierFlags.contains(.shift) {
            evaluateJavaScript("if (typeof ModelPositionPinchFromNative === 'function') { ModelPositionPinchFromNative(\(event.magnification * 10)) }")
        } else {
            evaluateJavaScript("if (typeof PinchFromNative === 'function') { PinchFromNative(\(event.magnification * 10), 0, 1) }")
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            return false
        }
        // 1文字（修飾キーなし）のショートカットキーをWKWebViewからアプリ側に確実にフォールバックさせる
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
                let key = chars.first
                if key == " " || key == "f" || key == "t" || key == "s" || key == "x" || key == "X" {
                    return false
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Weak Script Message Handler proxy (breaks Coordinator retain cycle)
// WKUserContentController holds a strong reference to any added message handler.
// Without this proxy, the Coordinator (and its WKWebView) are never released.
class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(ucc, didReceive: message)
    }
}

// MARK: - SwiftUI ラッパー
struct WebViewPreviewConfig {
    var exportPreset: String
    var orbitAngle: Double
    var orbitDirection: Int
    var moveAmount: Double
    var repeats: Double
    var moveAxis: String
    var swingPivot: Double
    var isSmoothTransition: Bool = true
    var isPlayContinuously: Bool = true
    var isLoopSequence: Bool = true
    var exportFrameDrop: Int = 60
    var useFrameDrop: Bool = false
    var exportShakeAmount: Double = 0.5
    var playbackSpeed: Double = 1.0
    var totalSequenceDuration: Double
    var playbackStartOffset: Double = 0.0
    var shakeSpeed: Double = 5.0
    var useShake: Bool = false
    var exportWidth: Double = 1920
    var exportHeight: Double = 1080
    var exportFrameSignal: Int = 0
    var exportProgress: Double = 0.0
    var isSpatialVideo: Bool = false
}

struct WebViewPreview: NSViewRepresentable {
    let url: URL?
    @Binding var stereoMode: Int
    @Binding var focus: Double
    @Binding var fov: Double
    @Binding var depth: Double
    @Binding var isSwapped: Bool
    @Binding var reloadSignal: Bool
    @Binding var nstSignal: Bool
    @Binding var saveImageSignal: Int
    @Binding var exportSpatialPhoto: Bool
    @Binding var exportPortraitPhoto: Bool
    @Binding var imageExportResolution: String
    @Binding var customExportImageLongSide: Double
    let isSharpMode: Bool
    @Binding var roll: Double
    @Binding var zoomSensitivity: Double
    @Binding var backgroundColor: String
    @Binding var isInteracting: Bool
    @Binding var modelOffset: Double
    @Binding var modelOffsetX: Double
    @Binding var modelOffsetY: Double
    @Binding var modelScale: Double
    @Binding var shouldBypassDebounce: Bool
    @AppStorage("showFPS") var showFPS: Bool = false
    @AppStorage("previewResolutionScale") var previewResolutionScale: Double = 1.0
    @AppStorage("restoreBlackPointEnabled") var restoreBlackPointEnabled: Bool = false
    @Binding var restoreBlackPoint: Double
    @Binding var brightness: Double
    @Binding var contrast: Double

    var lightingEnabled: Bool {
        get { AppSettings.shared.lightingEnabled }
        set { AppSettings.shared.lightingEnabled = newValue }
    }
    var lightAzimuth: Double {
        get { AppSettings.shared.lightAzimuth }
        set { AppSettings.shared.lightAzimuth = newValue }
    }
    var lightElevation: Double {
        get { AppSettings.shared.lightElevation }
        set { AppSettings.shared.lightElevation = newValue }
    }
    var lightIntensity: Double {
        get { AppSettings.shared.lightIntensity }
        set { AppSettings.shared.lightIntensity = newValue }
    }
    var ambientIntensity: Double {
        get { AppSettings.shared.ambientIntensity }
        set { AppSettings.shared.ambientIntensity = newValue }
    }
    var shadowContrast: Double {
        get { AppSettings.shared.shadowContrast }
        set { AppSettings.shared.shadowContrast = newValue }
    }

    @Binding var backgroundColorBottom: String
    @Binding var bgMode: Int
    @Binding var selectedBookmarkIds: Set<UUID>
    @Binding var isExportingVideo: Bool
    @Binding var prepareSignal: Int
    @Binding var captureBookmarkSignal: Int
    @Binding var autofocusSignal: Int
    @Binding var autoViewMatchSignal: Int
    @Binding var hasAutoCapturedInitial: Bool
    @Binding var isWaitingForInitialCapture: Bool
    @Binding var autoSaveEnabled: Bool
    @Binding var bookmarks: [Bookmark]
    @Binding var selectedBookmarkId: UUID?
    @Binding var jumpToBookmark: Bookmark?
    @Binding var isPreviewing: Bool
    @Binding var zoomInSignal: Bool
    @Binding var zoomOutSignal: Bool
    @Binding var isIndividualExportMode: Bool
    @Binding var exportFrameSignal: Int
    @Binding var exportProgress: Double
    @Binding var cameraX: Double
    @Binding var cameraY: Double
    @Binding var cameraZ: Double
    @Binding var cameraTheta: Double
    @Binding var cameraPhi: Double
    @Binding var isFullScreenPreview: Bool
    @Binding var isAutoCapturingInitialKeyframe: Bool

    var config: WebViewPreviewConfig
    
    var isActive: Bool = true
    var gpuReleaseSignal: Int = 0  // Flush GPU memory on scene switch
    var isDropEnabled: Bool = true

    var onFrameCaptured: ((NSImage) -> Void)?
    var onBookmarkCaptured: ((Bookmark) -> Void)?
    var onURLDropped: ((URL) -> Void)?
    var onAutoSaveTriggered: (() -> Void)?

    init(url: URL?, stereoMode: Binding<Int>, focus: Binding<Double>, fov: Binding<Double>, depth: Binding<Double>, isSwapped: Binding<Bool>, reloadSignal: Binding<Bool>, nstSignal: Binding<Bool>, saveImageSignal: Binding<Int>, exportSpatialPhoto: Binding<Bool>, exportPortraitPhoto: Binding<Bool>, imageExportResolution: Binding<String>, customExportImageLongSide: Binding<Double>, isSharpMode: Bool, roll: Binding<Double>, zoomSensitivity: Binding<Double>, backgroundColor: Binding<String>, isInteracting: Binding<Bool>, modelOffset: Binding<Double>, modelOffsetX: Binding<Double>, modelOffsetY: Binding<Double>, modelScale: Binding<Double>, shouldBypassDebounce: Binding<Bool>, restoreBlackPoint: Binding<Double>, brightness: Binding<Double>, contrast: Binding<Double>, backgroundColorBottom: Binding<String>, bgMode: Binding<Int>, isIndividualExportMode: Binding<Bool>, selectedBookmarkIds: Binding<Set<UUID>>, isExportingVideo: Binding<Bool>, prepareSignal: Binding<Int>, captureBookmarkSignal: Binding<Int>, autofocusSignal: Binding<Int>, autoViewMatchSignal: Binding<Int>, hasAutoCapturedInitial: Binding<Bool>, isWaitingForInitialCapture: Binding<Bool>, autoSaveEnabled: Binding<Bool>, bookmarks: Binding<[Bookmark]>, selectedBookmarkId: Binding<UUID?>, jumpToBookmark: Binding<Bookmark?>, isPreviewing: Binding<Bool>, zoomInSignal: Binding<Bool>, zoomOutSignal: Binding<Bool>, exportFrameSignal: Binding<Int>, exportProgress: Binding<Double>, cameraX: Binding<Double>, cameraY: Binding<Double>, cameraZ: Binding<Double>, cameraTheta: Binding<Double>, cameraPhi: Binding<Double>, config: WebViewPreviewConfig, isFullScreenPreview: Binding<Bool>, isAutoCapturingInitialKeyframe: Binding<Bool>, isActive: Bool = true, gpuReleaseSignal: Int = 0, isDropEnabled: Bool = true, onFrameCaptured: ((NSImage) -> Void)? = nil, onBookmarkCaptured: ((Bookmark) -> Void)? = nil, onURLDropped: ((URL) -> Void)? = nil, onAutoSaveTriggered: (() -> Void)? = nil) {
        self.url = url
        self._stereoMode = stereoMode
        self._focus = focus
        self._fov = fov
        self._depth = depth
        self._isSwapped = isSwapped
        self._reloadSignal = reloadSignal
        self._nstSignal = nstSignal
        self._saveImageSignal = saveImageSignal
        self._exportSpatialPhoto = exportSpatialPhoto
        self._exportPortraitPhoto = exportPortraitPhoto
        self._imageExportResolution = imageExportResolution
        self._customExportImageLongSide = customExportImageLongSide
        self.isSharpMode = isSharpMode
        self._roll = roll
        self._zoomSensitivity = zoomSensitivity
        self._backgroundColor = backgroundColor
        self._isInteracting = isInteracting
        self._modelOffset = modelOffset
        self._modelOffsetX = modelOffsetX
        self._modelOffsetY = modelOffsetY
        self._modelScale = modelScale
        self._shouldBypassDebounce = shouldBypassDebounce
        self._restoreBlackPoint = restoreBlackPoint
        self._brightness = brightness
        self._contrast = contrast
        self._backgroundColorBottom = backgroundColorBottom
        self._bgMode = bgMode
        self._isIndividualExportMode = isIndividualExportMode
        self._selectedBookmarkIds = selectedBookmarkIds
        self._isExportingVideo = isExportingVideo
        self._prepareSignal = prepareSignal
        self._captureBookmarkSignal = captureBookmarkSignal
        self._autofocusSignal = autofocusSignal
        self._autoViewMatchSignal = autoViewMatchSignal
        self._hasAutoCapturedInitial = hasAutoCapturedInitial
        self._isWaitingForInitialCapture = isWaitingForInitialCapture
        self._autoSaveEnabled = autoSaveEnabled
        self._bookmarks = bookmarks
        self._selectedBookmarkId = selectedBookmarkId
        self._jumpToBookmark = jumpToBookmark
        self._isPreviewing = isPreviewing
        self._zoomInSignal = zoomInSignal
        self._zoomOutSignal = zoomOutSignal
        self._cameraX = cameraX
        self._cameraY = cameraY
        self._cameraZ = cameraZ
        self._cameraTheta = cameraTheta
        self._cameraPhi = cameraPhi
        self._isFullScreenPreview = isFullScreenPreview
        self._isAutoCapturingInitialKeyframe = isAutoCapturingInitialKeyframe
        self.config = config
        self.isActive = isActive
        self.gpuReleaseSignal = gpuReleaseSignal
        self.isDropEnabled = isDropEnabled
        self._exportFrameSignal = exportFrameSignal
        self._exportProgress = exportProgress
        self.onFrameCaptured = onFrameCaptured
        self.onBookmarkCaptured = onBookmarkCaptured
        self.onURLDropped = onURLDropped
        self.onAutoSaveTriggered = onAutoSaveTriggered
    }


    func makeNSView(context: Context) -> DroppableWebView {
        let webConfiguration = WKWebViewConfiguration()

        // Use a UNIQUE process pool per WebView session so that when the
        // WebView is destroyed, macOS can fully reclaim the associated
        // HydraRenderingService GPU process and all its Metal allocations.
        // Sharing a pool would keep the GPU process alive indefinitely
        // and cause Metal buffer accumulation across launches.
        webConfiguration.processPool = WKProcessPool()

        // Non-persistent store: all data lives in RAM and is released with the WebView.
        webConfiguration.websiteDataStore = WKWebsiteDataStore.nonPersistent()

        webConfiguration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        webConfiguration.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        
        // Disable unnecessary system-level integrations to reduce Hydra/Compositor load
        webConfiguration.allowsAirPlayForMediaPlayback = false
        webConfiguration.preferences.isElementFullscreenEnabled = false
        webConfiguration.preferences.isTextInteractionEnabled = false
        if #available(macOS 13.3, *) {
            // Only enable developer extras (Inspector) if needed, currently on for debugging
            // webConfiguration.preferences.isDeveloperExtrasEnabled = true
        }
        
        // Wrap coordinator in a weak proxy to prevent WKUserContentController
        // from holding a strong reference to Coordinator (causing retain cycle & leak).
        let proxy = WeakScriptMessageHandler(context.coordinator)
        webConfiguration.userContentController.add(proxy, name: "frameReady")
        webConfiguration.userContentController.add(proxy, name: "bookmarkReady")
        webConfiguration.userContentController.add(proxy, name: "paramUpdate")
        webConfiguration.userContentController.add(proxy, name: "playbackProgress")
        webConfiguration.userContentController.add(proxy, name: "playbackFinished")
        webConfiguration.userContentController.add(proxy, name: "jsLog")
        webConfiguration.userContentController.add(proxy, name: "plyReady")
        webConfiguration.userContentController.add(proxy, name: "splatReady")

        let schemeHandler = SplatStereoSchemeHandler()
        webConfiguration.setURLSchemeHandler(schemeHandler, forURLScheme: "ssplat")

        if #available(macOS 14.0, *) {
            webConfiguration.defaultWebpagePreferences.allowsContentJavaScript = true
        } else {
            webConfiguration.preferences.javaScriptEnabled = true
        }

        let initialFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let webView = DroppableWebView(frame: initialFrame, configuration: webConfiguration)
        context.coordinator.currentWebView = webView  // Store reference immediately for cleanup
        webView.autoresizingMask = [.width, .height]
        
        webView.setValue(false, forKey: "drawsBackground")

        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }

        webView.navigationDelegate = context.coordinator
        webView.onURLDropped = { url in
            DispatchQueue.main.async {
                onURLDropped?(url)
            }
        }
        webView.onInteractionChanged = { [weak coordinator = context.coordinator] interacting in
            guard let coord = coordinator else { return }
            DispatchQueue.main.async {
                coord.parent.isInteracting = interacting
            }
        }
        webView.onDragInteractionChanged = { [weak coordinator = context.coordinator] (interacting: Bool, isDragging: Bool) in
            guard let coord = coordinator else { return }
            
            // 最新の親の状態から各プロパティを参照する
            let autoSave = coord.parent.autoSaveEnabled
            let isPreview = coord.parent.isPreviewing
            let isExporting = coord.parent.isExportingVideo
            
            // オートセーブのマスタースイッチがオフ、またはプレビュー中、ビデオ書き出し中なら無視
            guard autoSave else { return }
            guard !isPreview && !isExporting else { return }
            
            if interacting {
                // mouseDown: 操作開始を記録
                coord.isPhysicallyInteracting = true
                if isDragging {
                    // mouseDragged: 実際に動かした
                    coord.hasActuallyDragged = true
                }
            } else {
                // mouseUp: 実際にドラッグ（移動）があった場合のみオートセーブ
                let didDrag = coord.hasActuallyDragged
                coord.isPhysicallyInteracting = false
                coord.hasActuallyDragged = false
                
                guard didDrag else {
                    // クリックのみ（移動なし）は無視
                    return
                }
                
                DispatchQueue.main.async {
                    print("[Swift] Genuine physical drag (with movement) ended. Triggering onAutoSaveTriggered callback.")
                    coord.parent.onAutoSaveTriggered?()
                }
            }
        }
        
        webView.onZoomInteractionEnded = { [weak coordinator = context.coordinator] in
            guard let coord = coordinator else { return }
            let autoSave = coord.parent.autoSaveEnabled
            let isPreview = coord.parent.isPreviewing
            let isExporting = coord.parent.isExportingVideo
            
            guard autoSave else { return }
            guard !isPreview && !isExporting else { return }
            
            DispatchQueue.main.async {
                print("[Swift] Zoom interaction ended. Triggering onAutoSaveTriggered callback.")
                coord.parent.onAutoSaveTriggered?()
            }
        }

        context.coordinator.lastLoadedURL = self.url
        context.coordinator.loadHTML(into: webView, parent: self)

        webView.isHidden = !self.isDropEnabled
        return webView
    }

    func updateNSView(_ nsView: DroppableWebView, context: Context) {
        let coord = context.coordinator
        if coord.isTerminating {
            return
        }
        
        // プロジェクトファイルが開かれている場合、またはシート表示中はドラッグ＆ドロップを禁止
        nsView.isDropEnabled = self.isDropEnabled && AppSettings.shared.currentProjectPath == nil
        nsView.isHidden = !self.isDropEnabled
        coord.parent = self
        
        // タイムラインが表示されているかどうかのフラグを同期
        nsView.isTimelineVisible = !bookmarks.isEmpty && !isPreviewing && AppSettings.shared.isShowingTimeline && !isFullScreenPreview
        
        if shouldBypassDebounce {
            print("[Swift] shouldBypassDebounce detected! Clearing captureDebounceDeadline immediately.")
            coord.captureDebounceDeadline = Date()
            DispatchQueue.main.async {
                self.shouldBypassDebounce = false
            }
        }
        
        // Keep the coordinator's local guard in sync with SwiftUI state
        coord.hasAutoCapturedInitial = hasAutoCapturedInitial

        let wasPreviewing = coord.lastWasPreviewing
        let wasExporting = coord.lastWasExporting
        
        let forceParamUpdate = (wasPreviewing && !isPreviewing) || (wasExporting && !isExportingVideo) || coord.needsInitialSync
        
        // Immediate stop to prevent the animation loop from overwriting the upcoming parameter sync.
        // This ensures that when the JS engine stops, it doesn't perform one last frame update 
        // that ignores the interactive parameters we're about to send.
        if forceParamUpdate {
            // Safety stop: Always attempt to stop playback in JS when we detect the end signal.
            nsView.evaluateJavaScript("try { if (typeof StopInternalPlayback === 'function') { StopInternalPlayback(); } } catch(e) { console.error(e); }")
            coord.isInternalPlaybackActive = false
            coord.lastSyncedPlaybackStartKey = ""
            coord.lastSyncedPlaybackParamsKey = ""
            coord.lastPlaybackCommandTime = Date().timeIntervalSince1970
        }
        
        if saveImageSignal > coord.lastProcessedSaveImageID && isActive {
            // 現在描画されているビューの実サイズを取得
            let currentWidth = nsView.frame.width
            let currentHeight = nsView.frame.height
            
            // 安全のためのフォールバック値（サイズが極小、または未確定の場合）
            let width = currentWidth > 0 ? currentWidth : 800
            let height = currentHeight > 0 ? currentHeight : 600
            let aspect = width / height
            
            // 選択された画像解像度設定(720p, 1080p, 2160p)から動的に基準ピクセル数をマッピング
            let selectedRes = self.imageExportResolution
            let maxDimension: CGFloat
            let sbsHeight: CGFloat
            if selectedRes == "720p" {
                maxDimension = 1280
                sbsHeight = 720
            } else if selectedRes == "2160p" {
                maxDimension = 3840
                sbsHeight = 2160
            } else if selectedRes == "custom" {
                maxDimension = CGFloat(self.customExportImageLongSide)
                let oneEyeAspect = aspect / 2.0
                sbsHeight = (oneEyeAspect >= 1.0) ? round(maxDimension / oneEyeAspect) : maxDimension
            } else {
                maxDimension = 1920
                sbsHeight = 1080
            }
            
            let targetWidth: Int
            let targetHeight: Int
            
            if self.stereoMode == 0 {
                // Side-by-Sideでの画像書き出し時、アスペクト比を維持して縦（短辺）を解像度設定(720 / 1080 / 2160)にする
                targetHeight = Int(sbsHeight)
                targetWidth = Int(round(sbsHeight * aspect))
                print("[Swift] Side-by-Side解像度決定: アスペクト比を維持して縦(短辺)を\(targetHeight)pxに設定 -> \(targetWidth)x\(targetHeight)")
            } else {
                if aspect >= 1.0 {
                    targetWidth = Int(maxDimension)
                    targetHeight = Int(round(maxDimension / aspect))
                } else {
                    targetWidth = Int(round(maxDimension * aspect))
                    targetHeight = Int(maxDimension)
                }
            }
            
            // HEIC(HEVC)エンコーダは奇数サイズでエラーになるため、強制的に偶数に揃える
            let finalTargetWidth = targetWidth - (targetWidth % 2)
            let finalTargetHeight = targetHeight - (targetHeight % 2)
            
            print("[Swift] スナップショット解像度決定: \(Int(width))x\(Int(height)) (比率: \(String(format: "%.3f", aspect))) -> \(finalTargetWidth)x\(finalTargetHeight)")
            
            // 保存ダイアログを先に表示
            // 複数の WebView インスタンスが同時にダイアログを開くことや、
            // ダイアログを閉じた瞬間に SwiftUI の再評価ループによって再表示されるのを防ぐため、
            // グローバルロックとタイムスタンプベースの強力なデバウンス（クールダウン）を使用する
            let now = Date().timeIntervalSince1970
            if !Coordinator.globalIsPromptingForSave && (now - Coordinator.lastPromptTime > 1.5) {
                Coordinator.globalIsPromptingForSave = true
                Coordinator.lastPromptTime = now
                
                coord.promptForImageSave(url: self.url, targetWidth: finalTargetWidth, targetHeight: finalTargetHeight, nsView: nsView)
            }
            
            coord.lastProcessedSaveImageID = saveImageSignal
            return
        }

        if nstSignal && isActive {
            DispatchQueue.main.async { nstSignal = false }
            coord.loadHTML(into: nsView, parent: self, isNST: true)
            return 
        }

        // ─── Navigation signals: process BEFORE isLoading guard ────────────────
        // gpuReleaseSignal and reloadSignal MUST be consumed here, during the loading
        // phase, so they are not re-processed after isLoading becomes false.
        // If we skip them with "return" while isLoading==true, they fire again once
        // the page finishes loading – loading about:blank AFTER plyReady and wiping
        // the freshly injected PLY scene (→ blank gray screen).

        // GPU flush: consume signal immediately; skip about:blank when reloadSignal is
        // also set (loadHTML already performs a full reload, no need for about:blank).
        if gpuReleaseSignal > coord.lastProcessedGPUReleaseID && isActive {
            coord.lastProcessedGPUReleaseID = gpuReleaseSignal
            if !reloadSignal {
                nsView.load(URLRequest(url: URL(string: "about:blank")!))
            }
        }

        if reloadSignal && isActive {
            // Guard against redundant reloads caused by SwiftUI state update cycles
            if coord.lastProcessedReloadSignal { return }
            coord.lastProcessedReloadSignal = true
            
            DispatchQueue.main.async { reloadSignal = false }
            
            coord.autoCaptureWorkItem?.cancel() // Cancel any pending auto-capture from previous model
            DispatchQueue.main.async { isWaitingForInitialCapture = false }
            coord.isPageLoaded = false
            coord.lastLoadedURL = nil
            coord.lastInjectedPLYPath = url?.path
            coord.hasAutoCapturedInitial = false
            
            // Synchronize capture ID to prevent immediate capture trigger on the new page
            coord.lastProcessedCaptureID = captureBookmarkSignal
            
            coord.loadHTML(into: nsView, parent: self)
            return
        }
        // ────────────────────────────────────────────────────────────────────────

        if nsView.isLoading {
            return
        }

        // モデルの位置や大きさがデフォルト値にリセットされた場合、デバウンスを即時解除して確実にキャプチャされるようにする
        // lastSyncedの値が更新される（changedParamsの構築時）前に判定を行う必要があります。
        // SwiftUIのBinding更新遅延に影響されないよう、同期的・即座に更新される bookmarks 内のデータを直接チェックします。
        var isResettingInBookmarks = false
        if let selectedId = selectedBookmarkId,
           let selectedBookmark = bookmarks.first(where: { $0.id == selectedId }) {
            let isOffsetReset = selectedBookmark.modelOffset == 0.0 && coord.lastSyncedModelOffset != 0.0
            let isOffsetXReset = selectedBookmark.modelOffsetX == 0.0 && coord.lastSyncedModelOffsetX != 0.0
            let isOffsetYReset = selectedBookmark.modelOffsetY == 0.0 && coord.lastSyncedModelOffsetY != 0.0
            let isScaleReset = selectedBookmark.modelScale == 1.0 && coord.lastSyncedModelScale != 1.0
            
            if isOffsetReset || isOffsetXReset || isOffsetYReset || isScaleReset {
                isResettingInBookmarks = true
            }
        }
        
        if isResettingInBookmarks {
            coord.captureDebounceDeadline = Date()
        }

        var changedParams: [String: Any] = [:]
        
        if coord.lastSyncedStereoMode != stereoMode || forceParamUpdate { changedParams["stereoMode"] = stereoMode; coord.lastSyncedStereoMode = stereoMode }
        if coord.lastSyncedFocus != focus || forceParamUpdate { changedParams["focus"] = focus; coord.lastSyncedFocus = focus; coord.lastParamSentTimes["focus"] = Date() }
        if coord.lastSyncedFov != fov || forceParamUpdate { changedParams["fov"] = fov; coord.lastSyncedFov = fov; coord.lastParamSentTimes["fov"] = Date() }
        if coord.lastSyncedDepth != depth || forceParamUpdate { changedParams["depth"] = depth; coord.lastSyncedDepth = depth; coord.lastParamSentTimes["depth"] = Date() }
        if coord.lastSyncedIsSwapped != isSwapped || forceParamUpdate { changedParams["isSwapped"] = isSwapped; coord.lastSyncedIsSwapped = isSwapped }
        if coord.lastSyncedRoll != roll || forceParamUpdate { changedParams["roll"] = roll; coord.lastSyncedRoll = roll; coord.lastParamSentTimes["roll"] = Date() }
        if coord.hasReceivedInitialCameraParams {
            let forceCameraParamUpdate = forceParamUpdate || coord.needsInitialCameraSync
            if coord.lastSyncedCameraTheta != cameraTheta || forceCameraParamUpdate { changedParams["cameraTheta"] = cameraTheta; coord.lastSyncedCameraTheta = cameraTheta }
            if coord.lastSyncedCameraPhi != cameraPhi || forceCameraParamUpdate { changedParams["cameraPhi"] = cameraPhi; coord.lastSyncedCameraPhi = cameraPhi }
            if coord.lastSyncedSwingPivot != config.swingPivot || forceCameraParamUpdate { changedParams["swingPivot"] = config.swingPivot; coord.lastSyncedSwingPivot = config.swingPivot }
        }
        if coord.lastSyncedZoomSensitivity != zoomSensitivity || forceParamUpdate { changedParams["zoomSensitivity"] = zoomSensitivity; coord.lastSyncedZoomSensitivity = zoomSensitivity }
        if coord.lastSyncedBackgroundColor != backgroundColor || forceParamUpdate { changedParams["backgroundColor"] = backgroundColor; coord.lastSyncedBackgroundColor = backgroundColor }
        if coord.lastSyncedBackgroundColorBottom != backgroundColorBottom || forceParamUpdate { changedParams["backgroundColorBottom"] = backgroundColorBottom; coord.lastSyncedBackgroundColorBottom = backgroundColorBottom }
        if coord.lastSyncedBackgroundMode != bgMode || forceParamUpdate { changedParams["bgMode"] = bgMode; coord.lastSyncedBackgroundMode = bgMode }
        if coord.lastSyncedStereoBorderSize != AppSettings.shared.stereoBorderSize || forceParamUpdate { changedParams["stereoBorderSize"] = AppSettings.shared.stereoBorderSize; coord.lastSyncedStereoBorderSize = AppSettings.shared.stereoBorderSize }
        if coord.lastSyncedStereoBorderColor != AppSettings.shared.stereoBorderColor || forceParamUpdate { changedParams["stereoBorderColor"] = AppSettings.shared.stereoBorderColor; coord.lastSyncedStereoBorderColor = AppSettings.shared.stereoBorderColor }
        if coord.lastSyncedModelOffset != modelOffset || forceParamUpdate { changedParams["modelOffset"] = modelOffset; coord.lastSyncedModelOffset = modelOffset; coord.lastParamSentTimes["modelOffset"] = Date() }
        if coord.lastSyncedModelOffsetX != modelOffsetX || forceParamUpdate { changedParams["modelOffsetX"] = modelOffsetX; coord.lastSyncedModelOffsetX = modelOffsetX; coord.lastParamSentTimes["modelOffsetX"] = Date() }
        if coord.lastSyncedModelOffsetY != modelOffsetY || forceParamUpdate { changedParams["modelOffsetY"] = modelOffsetY; coord.lastSyncedModelOffsetY = modelOffsetY; coord.lastParamSentTimes["modelOffsetY"] = Date() }
        if coord.lastSyncedModelScale != modelScale || forceParamUpdate { changedParams["modelScale"] = modelScale; coord.lastSyncedModelScale = modelScale; coord.lastParamSentTimes["modelScale"] = Date() }
        if coord.lastSyncedShowFPS != showFPS || forceParamUpdate { changedParams["showFPS"] = showFPS; coord.lastSyncedShowFPS = showFPS }
        if coord.lastSyncedPreviewResolutionScale != previewResolutionScale || forceParamUpdate { changedParams["previewResolutionScale"] = previewResolutionScale; coord.lastSyncedPreviewResolutionScale = previewResolutionScale }
        let sharedSettings = AppSettings.shared
        if coord.lastSyncedIsHalfSBS != sharedSettings.isHalfSBS || forceParamUpdate { changedParams["isHalfSBS"] = sharedSettings.isHalfSBS; coord.lastSyncedIsHalfSBS = sharedSettings.isHalfSBS }
        if coord.lastSyncedLightingEnabled != sharedSettings.lightingEnabled || forceParamUpdate { changedParams["lightingEnabled"] = sharedSettings.lightingEnabled; coord.lastSyncedLightingEnabled = sharedSettings.lightingEnabled }
        if coord.lastSyncedLightAzimuth != sharedSettings.lightAzimuth || forceParamUpdate { changedParams["lightAzimuth"] = sharedSettings.lightAzimuth; coord.lastSyncedLightAzimuth = sharedSettings.lightAzimuth; coord.lastParamSentTimes["lightAzimuth"] = Date() }
        if coord.lastSyncedLightElevation != sharedSettings.lightElevation || forceParamUpdate { changedParams["lightElevation"] = sharedSettings.lightElevation; coord.lastSyncedLightElevation = sharedSettings.lightElevation; coord.lastParamSentTimes["lightElevation"] = Date() }
        if coord.lastSyncedLightIntensity != sharedSettings.lightIntensity || forceParamUpdate { changedParams["lightIntensity"] = sharedSettings.lightIntensity; coord.lastSyncedLightIntensity = sharedSettings.lightIntensity; coord.lastParamSentTimes["lightIntensity"] = Date() }
        if coord.lastSyncedAmbientIntensity != sharedSettings.ambientIntensity || forceParamUpdate { changedParams["ambientIntensity"] = sharedSettings.ambientIntensity; coord.lastSyncedAmbientIntensity = sharedSettings.ambientIntensity; coord.lastParamSentTimes["ambientIntensity"] = Date() }
        if coord.lastSyncedShadowContrast != sharedSettings.shadowContrast || forceParamUpdate { changedParams["shadowContrast"] = sharedSettings.shadowContrast; coord.lastSyncedShadowContrast = sharedSettings.shadowContrast; coord.lastParamSentTimes["shadowContrast"] = Date() }
        let activeRestoreBlackPoint = restoreBlackPoint * 0.5
        if coord.lastSyncedRestoreBlackPoint != activeRestoreBlackPoint || forceParamUpdate { changedParams["restoreBlackPoint"] = activeRestoreBlackPoint; coord.lastSyncedRestoreBlackPoint = activeRestoreBlackPoint }
        
        let activeBrightness = brightness * 0.3
        let activeContrast = contrast * 0.5
        if coord.lastSyncedBrightness != activeBrightness || forceParamUpdate { changedParams["brightness"] = activeBrightness; coord.lastSyncedBrightness = activeBrightness }
        if coord.lastSyncedContrast != activeContrast || forceParamUpdate { changedParams["contrast"] = activeContrast; coord.lastSyncedContrast = activeContrast }
        
        let hasNonResoChanges = changedParams.keys.contains { $0 != "previewResolutionScale" }
        
        if !changedParams.isEmpty && ((!isPreviewing && !isExportingVideo) || (!hasNonResoChanges)) {
            if let data = try? JSONSerialization.data(withJSONObject: changedParams),
               let json = String(data: data, encoding: .utf8) {
                nsView.evaluateJavaScript("if (typeof UpdateParamsFromNative === 'function') { UpdateParamsFromNative(\(json)) }")
                
                // Commit the state change ONLY after we successfully triggered the sync
                coord.lastWasPreviewing = isPreviewing
                coord.lastWasExporting = isExportingVideo
                coord.needsInitialSync = false
                if coord.hasReceivedInitialCameraParams {
                    coord.needsInitialCameraSync = false
                }
            }
        } else {
            // Even if no sync happened, keep the state tracker updated for cases where we are already in sync
            coord.lastWasPreviewing = isPreviewing
            coord.lastWasExporting = isExportingVideo
            coord.needsInitialSync = false
            if coord.hasReceivedInitialCameraParams {
                coord.needsInitialCameraSync = false
            }
        }


        if let currentPLYPath = url?.path {
            if coord.lastInjectedPLYPath != currentPLYPath {
                coord.lastInjectedPLYPath = currentPLYPath
                coord.pendingInjectionPath = currentPLYPath  // keep in sync for plyReady race guard
                
                // Cancel any pending auto-capture and hide waiting overlay immediately on new model load start
                coord.autoCaptureWorkItem?.cancel()
                coord.autoCaptureWorkItem = nil
                coord.hasActuallyDragged = false
                coord.isPhysicallyInteracting = false
                DispatchQueue.main.async {
                    self.isWaitingForInitialCapture = false
                }
                
                if coord.isPageLoaded {
                    coord.hasAutoCapturedInitial = false
                    coord.injectPLYData(into: nsView)
                } else {
                    print("[Swift] Model changed, loading HTML page first...")
                    coord.hasAutoCapturedInitial = false
                    coord.hasActuallyDragged = false
                    coord.isPhysicallyInteracting = false
                    coord.loadHTML(into: nsView, parent: self)
                }
                return
            } else {
                // モデルのパスが現在ロードされているものと同一の場合、モデルは既にWebViewにロードされています。
                // 再ロードは不要ですが、UIの操作ロックが解除されるように isModelLoading フラグを即座にクリアします。
                if AppSettings.shared.isModelLoading {
                    print("[Swift] Model path is identical to currently loaded model ('\(URL(fileURLWithPath: currentPLYPath).lastPathComponent)'). Skipping reload and clearing isModelLoading flag.")
                    DispatchQueue.main.async {
                        AppSettings.shared.isModelLoading = false
                    }
                }
            }
        } else {
            if coord.lastInjectedPLYPath != nil {
                coord.lastInjectedPLYPath = nil
                coord.pendingInjectionPath = nil
                coord.hasAutoCapturedInitial = false
                coord.hasActuallyDragged = false
                coord.isPhysicallyInteracting = false
                
                // Immediately freeze and reset JS render stabilization variables on model unload
                nsView.evaluateJavaScript("""
                (function() {
                    if (typeof splatReadySent !== 'undefined') splatReadySent = true;
                    if (typeof activeSplatFileName !== 'undefined') activeSplatFileName = "";
                    if (typeof loadCompleteTime !== 'undefined') loadCompleteTime = 0;
                })();
                """)
                
                // Cancel pending auto-capture on model unload
                coord.autoCaptureWorkItem?.cancel()
                coord.autoCaptureWorkItem = nil
                DispatchQueue.main.async {
                    self.isWaitingForInitialCapture = false
                }
            }
        }

        if prepareSignal > coord.lastProcessedPrepareID {
            let drop = config.useFrameDrop ? config.exportFrameDrop : 60
            nsView.evaluateJavaScript("if (typeof PrepareForExport === 'function') { PrepareForExport(\(config.isLoopSequence), \(drop), \(config.totalSequenceDuration)) }")
            coord.lastProcessedPrepareID = prepareSignal
        }

        if config.exportFrameSignal > coord.lastProcessedExportFrameID {
            print("[Swift] evaluateJavaScript: SetAnimationFrameFromNative isSpatialVideo=\(config.isSpatialVideo)")
            nsView.evaluateJavaScript("if (typeof SetAnimationFrameFromNative === 'function') { SetAnimationFrameFromNative(\(config.exportProgress), '\(config.exportPreset)', \(isExportingVideo), \(config.orbitAngle), \(config.orbitDirection), \(config.moveAmount), \(config.exportShakeAmount), \(config.repeats), \(config.exportWidth), \(config.exportHeight), '\(config.moveAxis)', \(config.swingPivot), \(config.shakeSpeed), \(config.useShake), \(config.isSpatialVideo)) }")
            coord.lastProcessedExportFrameID = config.exportFrameSignal
        }

        // Auto View Match signal
        if autoViewMatchSignal > coord.lastProcessedAutoViewMatchID && isActive {
            print("[Swift] Triggering AutoMatchSourceView JS call (signal: \(autoViewMatchSignal), last: \(coord.lastProcessedAutoViewMatchID))")
            nsView.evaluateJavaScript("if (typeof window.AutoMatchSourceView === 'function') { window.AutoMatchSourceView() } else { 'window.AutoMatchSourceView is not a function'; }") { (result, error) in
                if let error = error {
                    print("[Swift] JS Execution Error in AutoViewMatch: \(error.localizedDescription)")
                } else {
                    print("[Swift] JS Execution Success in AutoViewMatch: \(String(describing: result))")
                }
            }
            coord.lastProcessedAutoViewMatchID = autoViewMatchSignal
        }

        if captureBookmarkSignal > coord.lastProcessedCaptureID && isActive {
            let now = Date()
            if now >= coord.captureDebounceDeadline {
                print("[Swift] Triggering CaptureBookmark JS call (signal: \(captureBookmarkSignal), last: \(coord.lastProcessedCaptureID))")
                nsView.evaluateJavaScript("if (typeof CaptureBookmark === 'function') { CaptureBookmark() }")
                coord.captureDebounceDeadline = now.addingTimeInterval(1.5)
            } else {
                print("[Swift] Skipping rapid-fire CaptureBookmark (signal: \(captureBookmarkSignal)) - debounce active")
            }
            coord.lastProcessedCaptureID = captureBookmarkSignal
        }

        if autofocusSignal > coord.lastProcessedAutofocusID && isActive {
            print("[Swift] Triggering CalculateCenterAutoFocus JS call (signal: \(autofocusSignal), last: \(coord.lastProcessedAutofocusID))")
            nsView.evaluateJavaScript("if (typeof window.CalculateCenterAutoFocus === 'function') { window.CalculateCenterAutoFocus(\(cameraZ)) } else { 'window.CalculateCenterAutoFocus is not a function'; }") { (result, error) in
                if let error = error {
                    print("[Swift] JS Execution Error in AF: \(error.localizedDescription)")
                } else if let resultStr = result as? String, resultStr == "window.CalculateCenterAutoFocus is not a function" {
                    print("[Swift] JS Execution Error: window.CalculateCenterAutoFocus is not defined/exposed in window context.")
                } else {
                    print("[Swift] JS Execution Success in AF: \(String(describing: result))")
                }
            }
            coord.lastProcessedAutofocusID = autofocusSignal
        }

            let bookmarksToSync: [Bookmark]
            if isIndividualExportMode {
                let selected = bookmarks.filter { selectedBookmarkIds.contains($0.id) }
                bookmarksToSync = selected.isEmpty ? bookmarks : selected
            } else {
                bookmarksToSync = bookmarks
            }
            
            let selectedIdsKey = selectedBookmarkIds.map { $0.uuidString }.sorted().joined(separator: ",")
            let bookmarksContentKey = bookmarksToSync.map { 
                "\($0.id)_\($0.duration)_\($0.waitTime)_\($0.interpolation)_\(String(format: "%.1f", $0.position.first ?? 0))_\(Int($0.focus))_\(Int($0.depth))_\(Int($0.fov))_\(Int($0.roll))_\($0.useFrameDrop)_\($0.fps)_\($0.useCameraShake)_\($0.shakeSpeed)_\(String(format: "%.2f", $0.shakeAmount))_\($0.videoPreset)_\(Int($0.orbitAngle))_\($0.orbitDirection)_\($0.moveAxis)_\(String(format: "%.1f", $0.moveAmount))_\(String(format: "%.1f", $0.repeats))_\(String(format: "%.1f", $0.swingPivot))_\(String(format: "%.1f", $0.modelOffset))_\(String(format: "%.1f", $0.modelOffsetX))_\(String(format: "%.1f", $0.modelOffsetY))_\(String(format: "%.2f", $0.modelScale))_\($0.lightingEnabled ?? false)_\(String(format: "%.2f", $0.lightAzimuth ?? 0.0))_\(String(format: "%.2f", $0.lightElevation ?? 0.0))_\(String(format: "%.2f", $0.lightIntensity ?? 2.10))_\(String(format: "%.2f", $0.restoreBlackPoint ?? 0.0))_\(String(format: "%.2f", $0.brightness ?? 0.0))_\(String(format: "%.2f", $0.contrast ?? 0.0))" 
            }.joined(separator: "|")
            let bookmarkStateKey = "\(bookmarksToSync.count)_\(bookmarksContentKey)_\(config.isSmoothTransition)_\(config.isPlayContinuously)_\(config.isLoopSequence)_\(String(format: "%.2f", config.playbackSpeed))_\(config.exportPreset)_\(config.exportFrameDrop)_\(config.useFrameDrop)_\(isIndividualExportMode)_\(selectedIdsKey)"
            
            let playbackParamsKey = "\(String(format: "%.4f", config.totalSequenceDuration))_\(config.exportPreset)_\(String(format: "%.4f", config.orbitAngle))_\(config.orbitDirection)_\(String(format: "%.4f", config.moveAmount))_\(String(format: "%.4f", config.exportShakeAmount))_\(config.repeats)_\(config.moveAxis)_\(String(format: "%.4f", config.swingPivot))_\(config.isLoopSequence)_\(String(format: "%.4f", config.playbackStartOffset))_\(config.shakeSpeed)_\(config.useShake)_\(isIndividualExportMode)"
            
            let needsBookmarkSync = (coord.lastSyncedBookmarkStateKey != bookmarkStateKey)
            if needsBookmarkSync {
                // When previewing or exporting a specific range, we must sync bookmarks IMMEDIATELY
                // to ensure the JS engine has the correct subset before playback starts.
                let shouldForceImmediate = (isPreviewing || isExportingVideo)
                
                coord.queueBookmarkSync(
                    nsView: nsView,
                    bookmarks: bookmarksToSync,
                    isSmooth: config.isSmoothTransition,
                    isContinuous: config.isPlayContinuously,
                    isLoop: config.isLoopSequence,
                    speed: config.playbackSpeed,
                    preset: config.exportPreset,
                    globalFrameDrop: config.useFrameDrop ? config.exportFrameDrop : 60,
                    totalDuration: config.totalSequenceDuration,
                    forceImmediate: shouldForceImmediate
                )
                coord.lastSyncedBookmarkStateKey = bookmarkStateKey
            }

            if let bookmark = jumpToBookmark {
                if let data = try? JSONEncoder().encode(bookmark), let json = String(data: data, encoding: .utf8) {
                    nsView.evaluateJavaScript("try { if (typeof JumpToBookmark === 'function') { JumpToBookmark(\(json)) } } catch(e) { console.error(e); }")
                }
                DispatchQueue.main.async { jumpToBookmark = nil }
            }
            
            if isPreviewing {
                // CRITICAL: If we still need a bookmark sync, wait for the next update cycle 
                // to ensure JS has received the latest subset before we trigger StartInternalPlayback.
                if needsBookmarkSync {
                    return
                }
                
                let effectiveOffset = isIndividualExportMode ? 0.0 : config.playbackStartOffset
                let playbackStartKey = "\(config.exportPreset)_\(config.orbitDirection)_\(config.moveAxis)_\(String(format: "%.3f", effectiveOffset))"
                
                let now = Date().timeIntervalSince1970
                let timeSinceLastCommand = now - coord.lastPlaybackCommandTime
                
                let isSameKey = (coord.lastSyncedPlaybackStartKey == playbackStartKey)
                
                if !coord.isInternalPlaybackActive || !isSameKey {
                    // Always allow if key changed, or if it's been long enough
                    if !isSameKey || timeSinceLastCommand > 0.25 {
                        let js = "try { if (typeof StartInternalPlayback === 'function') { StartInternalPlayback(\(config.totalSequenceDuration), '\(config.exportPreset)', \(config.orbitAngle), \(config.orbitDirection), \(config.moveAmount), \(config.exportShakeAmount), \(config.repeats), '\(config.moveAxis)', \(config.isLoopSequence), \(effectiveOffset), \(config.swingPivot), \(config.shakeSpeed), \(config.useShake)); } } catch(e) { console.error(e); }"
                        nsView.evaluateJavaScript(js)
                        coord.lastPlaybackCommandTime = now
                        coord.isInternalPlaybackActive = true
                        coord.lastSyncedPlaybackStartKey = playbackStartKey
                    }
                } else if coord.lastSyncedPlaybackParamsKey != playbackParamsKey {
                    nsView.evaluateJavaScript("try { if (typeof UpdatePlaybackParams === 'function') { UpdatePlaybackParams(\(config.totalSequenceDuration), '\(config.exportPreset)', \(String(format: "%.4f", config.orbitAngle)), \(Int(config.orbitDirection)), \(String(format: "%.4f", config.moveAmount)), \(Int(config.repeats)), '\(config.moveAxis)', \(config.isLoopSequence), \(config.playbackStartOffset), \(String(format: "%.4f", config.swingPivot)), \(config.shakeSpeed), \(config.useShake)); } } catch(e) { console.error(e); }")
                    coord.lastSyncedPlaybackParamsKey = playbackParamsKey
                }
            } else {
                if coord.isInternalPlaybackActive {
                    // STOP playback immediately when requested. 
                    // No debounce here to ensure interactive controls resume instantly.
                    nsView.evaluateJavaScript("try { if (typeof StopInternalPlayback === 'function') { StopInternalPlayback(); } } catch(e) { console.error(e); }")
                    coord.isInternalPlaybackActive = false
                    coord.lastSyncedPlaybackStartKey = ""
                    coord.lastSyncedPlaybackParamsKey = ""
                    coord.lastPlaybackCommandTime = Date().timeIntervalSince1970
                }
                coord.lastSyncedPreset = config.exportPreset
            }
            

            if zoomInSignal && isActive {
                nsView.evaluateJavaScript("if (typeof zoomIn === 'function') { zoomIn() }")
                DispatchQueue.main.async { zoomInSignal = false }
            }
            if zoomOutSignal && isActive {
                nsView.evaluateJavaScript("if (typeof zoomOut === 'function') { zoomOut() }")
                DispatchQueue.main.async { zoomOutSignal = false }
            }
        }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    static func dismantleNSView(_ nsView: DroppableWebView, coordinator: Coordinator) {
        coordinator.performCleanup(on: nsView)
    }

    struct BookmarkJS: Codable {
        let id: UUID
        let position: [Double]
        let target: [Double]
        let up: [Double]
        let fov: Double
        let roll: Double
        let focus: Double
        let depth: Double
        let duration: Double
        let waitTime: Double
        let interpolation: String
        let fps: Int
        let useFrameDrop: Bool
        let useCameraShake: Bool
        let shakeSpeed: Int
        let videoPreset: String
        let orbitAngle: Double
        let orbitDirection: Int
        let moveAxis: String
        let moveAmount: Double
        let repeats: Double
        let swingPivot: Double
        let shakeAmount: Double
        let modelOffset: Double
        let modelOffsetX: Double
        let modelOffsetY: Double
        let modelScale: Double
        
        // リアルタイム陰影（ライティング）設定
        let lightingEnabled: Bool?
        let lightAzimuth: Double?
        let lightElevation: Double?
        let lightIntensity: Double?
        let ambientIntensity: Double?
        let shadowContrast: Double?
        
        // 画像調整設定
        let restoreBlackPoint: Double?
        let brightness: Double?
        let contrast: Double?
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: WebViewPreview
        var pendingFileURL: String? = nil
        var isPhysicallyInteracting: Bool = false
        var hasActuallyDragged: Bool = false  // mouseDragged が実際に呼ばれたかどうか（クリックのみでの誤発火防止）
        var initialFileHandled: Bool = false
        weak var currentWebView: WKWebView? = nil
        var isTerminating: Bool = false
        
        var lastSyncedBookmarksCount: Int = -1
        var lastSyncedIsSmooth: Bool = false
        var lastSyncedIsContinuous: Bool = false
        var lastSyncedIsLoop: Bool = false
        var lastSyncedSpeed: Double = -1.0
        var lastSyncedPreset: String = ""
        var lastSyncedTotalDuration: Double = -1.0
        var isInternalPlaybackActive: Bool = false
        var lastWasPreviewing: Bool = false
        var lastWasExporting: Bool = false
        var lastPlaybackCommandTime: TimeInterval = 0
        var lastSyncedPlaybackStartKey: String = ""
        var lastSyncedPlaybackParamsKey: String = ""
        var lastSyncedBookmarkStateKey: String = ""
        var lastLoadedURL: URL? = nil
        var lastInjectedPLYPath: String? = nil
        /// The PLY path that was active when loadHTML() was called.
        /// Used by injectPLYData() to avoid a race where outputPLYURL changes
        /// between loadHTML() and the plyReady callback firing.
        var pendingInjectionPath: String? = nil
        var isPageLoaded: Bool = false
        var isLoadingPage: Bool = false
        
        var lastProcessedExportFrameID: Int = 0
        var lastProcessedPrepareID: Int = 0
        var lastProcessedCaptureID: Int = 0
        var lastProcessedAutofocusID: Int = 0
        var lastProcessedAutoViewMatchID: Int = 0
        var lastProcessedSaveImageID: Int = 0
        var captureDebounceDeadline: Date = .distantPast  // Prevents rapid-fire cascades from slider re-renders
        var lastProcessedGPUReleaseID: Int = 0  // Tracks GPU flush signal
        var hasAutoCapturedInitial = false
        
        // SwiftからJSへ最後にパラメータを送信した時間を記録するディクショナリ（上書き競合回避用）
        var lastParamSentTimes: [String: Date] = [:]
        
        // アプリ全体で保存ダイアログが多重起動するのを防ぐグローバルフラグとクールダウンタイマー
        static var globalIsPromptingForSave = false
        static var lastPromptTime: TimeInterval = 0

        func loadHTML(into webView: WKWebView, parent: WebViewPreview, isNST: Bool = false) {
            if isLoadingPage { return }
            isLoadingPage = true
            isPageLoaded = false

            // Free the current WebGL context before loading a new page.
            // This forces HydraRenderingService to release Metal buffers immediately
            // rather than waiting for GC, preventing accumulation across PLY switches.
            webView.evaluateJavaScript("""
            (function() {
                try {
                    if (typeof CleanupEngine === 'function') { CleanupEngine(); }
                    var canvas = document.querySelector('canvas');
                    if (canvas) {
                        var gl = canvas.getContext('webgl2') || canvas.getContext('webgl');
                        if (gl) {
                            var ext = gl.getExtension('WEBGL_lose_context');
                            if (ext) { ext.loseContext(); }
                        }
                    }
                } catch(e) {}
            })();
            """)

            guard let htmlURL = Bundle.main.url(forResource: "gaus3d", withExtension: "html") else {
                print("[Swift] ERROR: gaus3d.html not found in bundle!")
                return
            }
            let bundleDir = htmlURL.deletingLastPathComponent()
            
            var queryString = "?nreso=1"
            queryString += "&mode=\(parent.isSharpMode ? 0 : 1)"
            queryString += "&st=\(parent.stereoMode)"
            queryString += "&swap=\(parent.isSwapped ? 1 : 0)"
            queryString += "&roll=\(parent.roll)"
            if isNST { queryString += "&nst=1" }
            if let encodedBG = parent.backgroundColor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                queryString += "&bg=\(encodedBG)"
            }
            queryString += "&bsize=\(AppSettings.shared.stereoBorderSize)"
            if let encodedBCol = AppSettings.shared.stereoBorderColor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                queryString += "&bcol=\(encodedBCol)"
            }
            queryString += "&preso=\(AppSettings.shared.previewResolutionScale)"
            queryString += "&lighting=\(parent.lightingEnabled ? 1 : 0)"
            queryString += "&laz=\(parent.lightAzimuth)"
            queryString += "&lel=\(parent.lightElevation)"
            queryString += "&li=\(parent.lightIntensity)"
            queryString += "&ai=\(parent.ambientIntensity)"
            queryString += "&sc=\(parent.shadowContrast)"
            let activeBP = parent.restoreBlackPoint * 0.5
            queryString += "&restorebp=\(activeBP)"
            let activeBr = parent.brightness * 0.3
            let activeCo = parent.contrast * 0.5
            queryString += "&brightness=\(activeBr)"
            queryString += "&contrast=\(activeCo)"

            self.hasReceivedInitialCameraParams = false
            self.needsInitialSync = true
            self.needsInitialCameraSync = true

            if let plyURL = parent.url {
                // Start security-scoped access so the app process can read this file after page load.
                _ = plyURL.startAccessingSecurityScopedResource()
                self.lastInjectedPLYPath = plyURL.path
                // Snapshot the target PLY at load-start time. This prevents the race where
                // outputPLYURL is updated (e.g. by a second SHARP run completing) before
                // plyReady fires, which would inject the wrong file into the loading page.
                self.pendingInjectionPath = plyURL.path
                // NOTE: PLY data is injected via userContentController("plyReady")
            } else {
                self.pendingInjectionPath = nil
            }

            // Use the clean htmlURL directly and append query string via string manipulation
            let finalURLString = htmlURL.absoluteString + queryString
            if let loadURL = URL(string: finalURLString) {
                print("[Swift] loadFileURL: \(loadURL.lastPathComponent) allowingReadAccessTo: \(bundleDir.path)")
                webView.loadFileURL(loadURL, allowingReadAccessTo: bundleDir)
            }
        }
        
        // Parameter cache for change detection
        var lastSyncedStereoMode: Int = -1
        var lastSyncedFocus: Double = -1.0
        var lastSyncedFov: Double = -1.0
        var lastSyncedDepth: Double = -1.0
        var lastSyncedIsSwapped: Bool = false
        var lastSyncedIsHalfSBS: Bool = false
        var lastSyncedRoll: Double = -1.0
        var lastSyncedShowFPS: Bool = false
        var lastSyncedZoomSensitivity: Double = -1.0
        var lastSyncedBackgroundColor: String = ""
        var lastSyncedBackgroundColorBottom: String = ""
        var lastSyncedBackgroundMode: Int = -1
        var lastSyncedModelOffset: Double = -999.0
        var lastSyncedModelOffsetX: Double = -999.0
        var lastSyncedModelOffsetY: Double = -999.0
        var lastSyncedModelScale: Double = -999.0
        var lastSyncedStereoBorderSize: Double = -1.0
        var lastSyncedStereoBorderColor: String = ""
        var lastSyncedPreviewResolutionScale: Double = -1.0
        var lastSyncedLightingEnabled: Bool = false
        var lastSyncedLightAzimuth: Double = -999.0
        var lastSyncedLightElevation: Double = -999.0
        var lastSyncedLightIntensity: Double = -999.0
        var lastSyncedAmbientIntensity: Double = -999.0
        var lastSyncedShadowContrast: Double = -999.0
        var lastSyncedRestoreBlackPoint: Double = -999.0
        var lastSyncedBrightness: Double = -999.0
        var lastSyncedContrast: Double = -999.0
        var lastSyncedCameraTheta: Double = -999.0
        var lastSyncedCameraPhi: Double = -999.0
        var hasReceivedInitialCameraParams: Bool = false
        var lastSyncedSwingPivot: Double = -999.0
        var needsInitialSync: Bool = true
        var needsInitialCameraSync: Bool = true
        
        var autoCaptureWorkItem: DispatchWorkItem?
        var lastProcessedReloadSignal = false
        private var bookmarkSyncWorkItem: DispatchWorkItem?
        private var pendingSyncData: (bookmarks: [Bookmark], isSmooth: Bool, isContinuous: Bool, isLoop: Bool, speed: Double, preset: String, globalFrameDrop: Int, totalDuration: Double)?

        init(_ parent: WebViewPreview) {
            self.parent = parent
            
            // CRITICAL: Initialize processed signal IDs to match the parent's current 
            // binding values upon coordinator instantiation. This prevents the newly 
            // allocated Coordinator from falsely detecting old retained binding values 
            // as "newly incoming changes" (which otherwise happens because Coordinator IDs 
            // default to 0 while SwiftUI bindings retain their last positive values across 
            // view recreations).
            self.lastProcessedCaptureID = parent.captureBookmarkSignal
            self.lastProcessedAutofocusID = parent.autofocusSignal
            self.lastProcessedAutoViewMatchID = parent.autoViewMatchSignal
            self.lastProcessedExportFrameID = parent.config.exportFrameSignal
            self.lastProcessedPrepareID = parent.prepareSignal
            self.lastProcessedSaveImageID = parent.saveImageSignal
            self.lastProcessedGPUReleaseID = parent.gpuReleaseSignal
            
            super.init()
            
            // Register for app termination to ensure we cleanup GPU resources
            NotificationCenter.default.addObserver(self, selector: #selector(cleanup), name: NSApplication.willTerminateNotification, object: nil)
        }

        @objc func cleanup() {
            isTerminating = true
            autoCaptureWorkItem?.cancel()
            autoCaptureWorkItem = nil
            
            guard let webView = currentWebView else { return }
            print("[Swift] Deep cleaning WebView resources...")
            performCleanup(on: webView)
        }

        func performCleanup(on webView: WKWebView) {
            print("[Swift] Performing WebView cleanup...")

            // 1. App-level GPU resource disposal + explicit WebGL context teardown.
            //    Losing the WebGL context forces the GPU driver to immediately release
            //    all Metal buffers allocated for 3DGS rendering in HydraRenderingService.
            let gpuReleaseJS = """
            (function() {
                try {
                    if (typeof CleanupEngine === 'function') { CleanupEngine(); }
                    var canvas = document.querySelector('canvas');
                    if (canvas) {
                        var gl = canvas.getContext('webgl2') || canvas.getContext('webgl');
                        if (gl) {
                            var ext = gl.getExtension('WEBGL_lose_context');
                            if (ext) { ext.loseContext(); }
                        }
                    }
                } catch(e) {}
            })();
            """
            webView.evaluateJavaScript(gpuReleaseJS)

            // 2. Load about:blank to unload the page and release remaining page assets
            webView.load(URLRequest(url: URL(string: "about:blank")!))

            // 3. Stop loading and clear delegates immediately
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil

            // 4. Remove message handlers to break retain cycles
            let ucc = webView.configuration.userContentController
            for name in ["frameReady", "bookmarkReady", "paramUpdate",
                         "playbackProgress", "playbackFinished", "jsLog", "plyReady", "splatReady"] {
                ucc.removeScriptMessageHandler(forName: name)
            }

            // 5. Purge ephemeral data store (belt-and-suspenders)
            let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
            webView.configuration.websiteDataStore.removeData(ofTypes: dataTypes,
                                                              modifiedSince: Date(timeIntervalSince1970: 0)) {
                print("[Swift] WebView data store purged.")
            }

            // 6. Remove from view hierarchy
            webView.removeFromSuperview()

            currentWebView = nil
        }

        deinit {
            cleanup()
            NotificationCenter.default.removeObserver(self)
        }

        func queueBookmarkSync(nsView: WKWebView, bookmarks: [Bookmark], isSmooth: Bool, isContinuous: Bool, isLoop: Bool, speed: Double, preset: String, globalFrameDrop: Int, totalDuration: Double, forceImmediate: Bool = false) {
            self.pendingSyncData = (bookmarks, isSmooth, isContinuous, isLoop, speed, preset, globalFrameDrop, totalDuration)
            
            bookmarkSyncWorkItem?.cancel()
            
            let workItem = DispatchWorkItem { [weak self, weak nsView] in
                guard let self = self, let nsView = nsView, let data = self.pendingSyncData else { return }
                
                // Strip thumbnails to keep IPC payload small
                let bookmarksJS = data.bookmarks.map { b in
                    BookmarkJS(
                        id: b.id,
                        position: b.position,
                        target: b.target,
                        up: b.up,
                        fov: b.fov,
                        roll: b.roll,
                        focus: b.focus,
                        depth: b.depth,
                        duration: b.duration,
                        waitTime: b.waitTime,
                        interpolation: b.interpolation,
                        fps: b.fps,
                        useFrameDrop: b.useFrameDrop,
                        useCameraShake: b.useCameraShake,
                        shakeSpeed: b.shakeSpeed,
                        videoPreset: b.videoPreset,
                        orbitAngle: b.orbitAngle,
                        orbitDirection: b.orbitDirection,
                        moveAxis: b.moveAxis,
                        moveAmount: b.moveAmount,
                        repeats: b.repeats,
                        swingPivot: b.swingPivot,
                        shakeAmount: b.shakeAmount,
                        modelOffset: b.modelOffset,
                        modelOffsetX: b.modelOffsetX,
                        modelOffsetY: b.modelOffsetY,
                        modelScale: b.modelScale,
                        lightingEnabled: b.lightingEnabled,
                        lightAzimuth: b.lightAzimuth,
                        lightElevation: b.lightElevation,
                        lightIntensity: b.lightIntensity,
                        ambientIntensity: b.ambientIntensity,
                        shadowContrast: b.shadowContrast,
                        restoreBlackPoint: b.restoreBlackPoint,
                        brightness: b.brightness,
                        contrast: b.contrast
                    )
                }
                
                if let encoded = try? JSONEncoder().encode(bookmarksJS), 
                   let json = String(data: encoded, encoding: .utf8) {
                    nsView.evaluateJavaScript("try { if (typeof SyncBookmarks === 'function') { SyncBookmarks(\(json), \(data.isSmooth), \(data.isContinuous), \(data.isLoop), \(data.speed), \(data.globalFrameDrop), \(data.totalDuration)) } } catch(e) { console.error(e); }")
                    
                    self.lastSyncedBookmarksCount = data.bookmarks.count
                    self.lastSyncedTotalDuration = data.bookmarks.reduce(0.0) { $0 + $1.duration + $1.waitTime }
                    self.lastSyncedIsSmooth = data.isSmooth
                    self.lastSyncedIsContinuous = data.isContinuous
                    self.lastSyncedIsLoop = data.isLoop
                    self.lastSyncedSpeed = data.speed
                    self.lastSyncedPreset = data.preset
                }
                self.bookmarkSyncWorkItem = nil
            }
            
            bookmarkSyncWorkItem = workItem
            if forceImmediate {
                workItem.perform()
            } else {
                // 250ms debounce to prevent IPC flooding with large JSON payloads
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            print("WebContent process terminated (crashed). Reloading...")
            resetSyncState()
            webView.reload()
        }

        func resetSyncState() {
            // Cancel any pending auto-capture tasks immediately on reset
            autoCaptureWorkItem?.cancel()
            autoCaptureWorkItem = nil
            
            lastSyncedBookmarksCount = -1
            lastSyncedIsSmooth = false
            lastSyncedIsContinuous = false
            lastSyncedIsLoop = false
            lastSyncedSpeed = -1.0
            lastSyncedPreset = ""
            lastSyncedTotalDuration = -1.0
            isInternalPlaybackActive = false
            lastSyncedPlaybackStartKey = ""
            lastSyncedPlaybackParamsKey = ""
            lastSyncedBookmarkStateKey = ""
            
            lastInjectedPLYPath = nil
            pendingInjectionPath = nil
            hasAutoCapturedInitial = false
            
            // NOTE: Do NOT reset lastProcessed signal IDs to parent bindings here.
            // On crash-induced reload, parent bindings may temporarily return 0 due to SwiftUI state detachment,
            // which would trigger accidental duplicate JS executions (like multiple CaptureBookmark calls) 
            // once the page reloads. Keep the last processed IDs to maintain continuity.
            
            lastSyncedStereoMode = -1
            lastSyncedFocus = -1.0
            lastSyncedFov = -1.0
            lastSyncedDepth = -1.0
            lastSyncedIsSwapped = false
            lastSyncedIsHalfSBS = false
            lastSyncedRoll = -1.0
            lastSyncedZoomSensitivity = -1.0
            lastSyncedBackgroundColor = ""
            lastSyncedBackgroundColorBottom = ""
            lastSyncedStereoBorderSize = -1.0
            lastSyncedStereoBorderColor = ""
            lastSyncedCameraTheta = -999.0
            lastSyncedCameraPhi = -999.0
        }
        private func toDouble(_ value: Any?) -> Double? {
            if let d = value as? Double { return d }
            if let i = value as? Int { return Double(i) }
            if let n = value as? NSNumber { return n.doubleValue }
            return nil
        }


        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "plyReady" {
                // JS module is fully initialized - NOW safe to inject PLY data.
                print("[Swift] plyReady received. Syncing params and injecting PLY data...")
                
                let params: [String: Any] = [
                    "stereoMode": parent.stereoMode,
                    "focus": parent.focus,
                    "fov": parent.fov,
                    "depth": parent.depth,
                    "isSwapped": parent.isSwapped,
                    "isHalfSBS": AppSettings.shared.isHalfSBS,
                    "roll": parent.roll,
                    "zoomSensitivity": parent.zoomSensitivity,
                    "backgroundColor": parent.backgroundColor,
                    "backgroundColorBottom": parent.backgroundColorBottom,
                    "bgMode": parent.bgMode,
                    "stereoBorderSize": AppSettings.shared.stereoBorderSize,
                    "stereoBorderColor": AppSettings.shared.stereoBorderColor,
                    "showFPS": parent.showFPS,
                    "lightingEnabled": parent.lightingEnabled,
                    "lightAzimuth": parent.lightAzimuth,
                    "lightElevation": parent.lightElevation,
                    "lightIntensity": parent.lightIntensity,
                    "ambientIntensity": parent.ambientIntensity,
                    "shadowContrast": parent.shadowContrast,
                    "restoreBlackPoint": parent.restoreBlackPoint * 0.5,
                    "brightness": parent.brightness * 0.3,
                    "contrast": parent.contrast * 0.5
                ]
                
                if let data = try? JSONSerialization.data(withJSONObject: params),
                   let json = String(data: data, encoding: .utf8) {
                    message.webView?.evaluateJavaScript("if (typeof UpdateParamsFromNative === 'function') { UpdateParamsFromNative(\(json)) }")
                    
                    self.lastSyncedStereoMode = parent.stereoMode
                    self.lastSyncedFocus = parent.focus
                    self.lastSyncedFov = parent.fov
                    self.lastSyncedDepth = parent.depth
                    self.lastSyncedIsSwapped = parent.isSwapped
                    self.lastSyncedIsHalfSBS = AppSettings.shared.isHalfSBS
                    self.lastSyncedRoll = parent.roll
                    self.lastSyncedZoomSensitivity = parent.zoomSensitivity
                    self.lastSyncedBackgroundColor = parent.backgroundColor
                    self.lastSyncedBackgroundColorBottom = parent.backgroundColorBottom
                    self.lastSyncedBackgroundMode = parent.bgMode
                    self.lastSyncedStereoBorderSize = AppSettings.shared.stereoBorderSize
                    self.lastSyncedStereoBorderColor = AppSettings.shared.stereoBorderColor
                    self.lastSyncedShowFPS = parent.showFPS
                    self.lastSyncedLightingEnabled = parent.lightingEnabled
                    self.lastSyncedLightAzimuth = parent.lightAzimuth
                    self.lastSyncedLightElevation = parent.lightElevation
                    self.lastSyncedLightIntensity = parent.lightIntensity
                    self.lastSyncedAmbientIntensity = parent.ambientIntensity
                    self.lastSyncedShadowContrast = parent.shadowContrast
                    self.lastSyncedRestoreBlackPoint = parent.restoreBlackPoint * 0.5
                    self.lastSyncedBrightness = parent.brightness * 0.3
                    self.lastSyncedContrast = parent.contrast * 0.5
                }

                self.lastProcessedReloadSignal = false // Reset reload guard
                injectPLYData(into: message.webView)
            }

            if message.name == "paramUpdate", let body = message.body as? [String: Any] {
                // モデル読込中（1.5秒の描画安定化処理中を含む）は、古いモデルの描画ループから届く不要なパラメータ更新を無視する
                if AppSettings.shared.isModelLoading {
                    return
                }
                
                // UNDO/REDOの処理が現在進行中（連打時含む）である場合、JS側からのパラメータ上書きフィードバックを完全に無視する。
                // これにより、連打によって巻き戻された設定値が、JSから非同期に遅れて送られてくる古い状態によって汚染されるのを防ぎます。
                if let webView = message.webView,
                   let um = webView.window?.undoManager,
                   um.isUndoing || um.isRedoing {
                    return
                }
                
                DispatchQueue.main.async { [self] in
                    let now = Date()
                    let guardDuration: TimeInterval = 0.8
                    
                    if let f = toDouble(body["focus"]), self.parent.focus != f {
                        let lastSent = self.lastParamSentTimes["focus"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.focus = f
                            self.lastSyncedFocus = f
                        }
                    }
                    if let fov = toDouble(body["fov"]), self.parent.fov != fov {
                        let lastSent = self.lastParamSentTimes["fov"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.fov = fov
                            self.lastSyncedFov = fov
                        }
                    }
                    if let d = toDouble(body["depth"]), self.parent.depth != d {
                        let lastSent = self.lastParamSentTimes["depth"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.depth = d
                            self.lastSyncedDepth = d
                        }
                    }
                    if let r = toDouble(body["roll"]), self.parent.roll != r {
                        let lastSent = self.lastParamSentTimes["roll"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.roll = r
                            self.lastSyncedRoll = r
                        }
                    }
                    if let cx = toDouble(body["cameraX"]), self.parent.cameraX != cx { self.parent.cameraX = cx }
                    if let cy = toDouble(body["cameraY"]), self.parent.cameraY != cy { self.parent.cameraY = cy }
                    if let cz = toDouble(body["cameraZ"]), self.parent.cameraZ != cz { self.parent.cameraZ = cz }
                    // JS からの角度フィードバック：cameraTheta/cameraPhi を更新し、
                    // lastSynced も同時に更新することで Swift→JS への再送信（ループ）を防ぐ
                    if let ct = toDouble(body["cameraTheta"]), self.parent.cameraTheta != ct {
                        self.parent.cameraTheta = ct
                        self.lastSyncedCameraTheta = ct
                    }
                    if let cp = toDouble(body["cameraPhi"]), self.parent.cameraPhi != cp {
                        self.parent.cameraPhi = cp
                        self.lastSyncedCameraPhi = cp
                    }
                    self.hasReceivedInitialCameraParams = true
                    
                    if let la = toDouble(body["lightAzimuth"]), self.parent.lightAzimuth != la {
                        let lastSent = self.lastParamSentTimes["lightAzimuth"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.lightAzimuth = la
                            self.lastSyncedLightAzimuth = la
                        }
                    }
                    if let le = toDouble(body["lightElevation"]), self.parent.lightElevation != le {
                        let lastSent = self.lastParamSentTimes["lightElevation"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.lightElevation = le
                            self.lastSyncedLightElevation = le
                        }
                    }
                    if let li = toDouble(body["lightIntensity"]), self.parent.lightIntensity != li {
                        let lastSent = self.lastParamSentTimes["lightIntensity"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.lightIntensity = li
                            self.lastSyncedLightIntensity = li
                        }
                    }
                    if let ai = toDouble(body["ambientIntensity"]), self.parent.ambientIntensity != ai {
                        let lastSent = self.lastParamSentTimes["ambientIntensity"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.ambientIntensity = ai
                            self.lastSyncedAmbientIntensity = ai
                        }
                    }
                    if let sc = toDouble(body["shadowContrast"]), self.parent.shadowContrast != sc {
                        let lastSent = self.lastParamSentTimes["shadowContrast"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.shadowContrast = sc
                            self.lastSyncedShadowContrast = sc
                        }
                    }
                    if let mx = toDouble(body["modelX"]), self.parent.modelOffsetX != mx {
                        let lastSent = self.lastParamSentTimes["modelOffsetX"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.modelOffsetX = mx
                            self.lastSyncedModelOffsetX = mx
                        }
                    }
                    if let my = toDouble(body["modelY"]), self.parent.modelOffsetY != my {
                        let lastSent = self.lastParamSentTimes["modelOffsetY"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.modelOffsetY = my
                            self.lastSyncedModelOffsetY = my
                        }
                    }
                    if let mz = toDouble(body["modelZ"]), self.parent.modelOffset != mz {
                        let lastSent = self.lastParamSentTimes["modelOffset"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.modelOffset = mz
                            self.lastSyncedModelOffset = mz
                        }
                    }
                    if let ms = toDouble(body["modelScale"]), self.parent.modelScale != ms {
                        let lastSent = self.lastParamSentTimes["modelScale"] ?? .distantPast
                        if now.timeIntervalSince(lastSent) > guardDuration {
                            self.parent.modelScale = ms
                            self.lastSyncedModelScale = ms
                        }
                    }
                }
            }

            if message.name == "splatReady" {
                // Check if the ready event is for the CURRENTLY expected model to prevent stale race triggers
                var incomingFileName: String? = nil
                if let body = message.body as? [String: Any], let name = body["fileName"] as? String {
                    incomingFileName = name
                } else if let bodyStr = message.body as? String {
                    incomingFileName = bodyStr
                }
                
                let expectedFileName = parent.url?.lastPathComponent
                print("[Swift] splatReady received for file: '\(incomingFileName ?? "nil")', expected: '\(expectedFileName ?? "nil")'")
                
                if let incoming = incomingFileName, let expected = expectedFileName {
                    if incoming != expected {
                        print("[Swift] Ignored splatReady for stale/old model '\(incoming)' (current model is '\(expected)')")
                        return
                    }
                }

                DispatchQueue.main.async {
                    AppSettings.shared.isModelLoading = false
                }

                // Check local guard first to avoid races with SwiftUI state
                if self.hasAutoCapturedInitial { return }
                self.hasAutoCapturedInitial = true
                
                // Dispatch all SwiftUI state reads/writes, UI modifications and capture task registrations to the main thread
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    
                    self.parent.hasAutoCapturedInitial = true
                    
                    // The 3D model is definitively loaded and added to the scene.
                    // This is the correct time to jump to a bookmark.
                    print("[Swift] splatReady received. Performing auto-jump...")
                    
                    if let selectedId = self.parent.selectedBookmarkId,
                       let bookmark = self.parent.bookmarks.first(where: { $0.id == selectedId }) {
                        if let data = try? JSONEncoder().encode(bookmark), 
                           let json = String(data: data, encoding: .utf8) {
                            message.webView?.evaluateJavaScript("try { if (typeof JumpToBookmark === 'function') { JumpToBookmark(\(json)) } } catch(e) { console.error(e); }")
                        }
                    }
                    
                    // If this is a fresh load (no bookmarks), add an initial keyframe automatically.
                    // We use a cancellable DispatchWorkItem to avoid duplicate keyframes if splatReady fires multiple times,
                    // and use a 1.0s delay to ensure the 3D scene is fully rendered even for large models.
                    if self.parent.bookmarks.isEmpty {
                        self.autoCaptureWorkItem?.cancel()
                        
                        let workItem = DispatchWorkItem { [weak self] in
                            guard let self = self else { return }
                            // Final check before capturing to ensure no bookmarks were added manually in the meantime
                            if self.parent.bookmarks.isEmpty && self.isPageLoaded {
                                print("[Swift] Render stabilization delay passed. Capturing initial keyframe now.")
                                self.parent.isAutoCapturingInitialKeyframe = true
                                self.parent.captureBookmarkSignal += 1
                                
                                // Delay auto-save activation by 2.0s after initial capture to dodge the post-capture SwiftUI binding/slider update storms
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                                    guard let self = self else { return }
                                    self.hasActuallyDragged = false
                                    self.isPhysicallyInteracting = false
                                    self.parent.autoSaveEnabled = true
                                    print("[Swift] Auto-save feature enabled (initial capture stable).")
                                }
                            } else {
                                // If manually added or not loaded, enable auto-save immediately
                                DispatchQueue.main.async { [weak self] in
                                    guard let self = self else { return }
                                    self.hasActuallyDragged = false
                                    self.isPhysicallyInteracting = false
                                    self.parent.autoSaveEnabled = true
                                }
                            }
                            self.autoCaptureWorkItem = nil
                            self.parent.isWaitingForInitialCapture = false
                        }
                        
                        self.autoCaptureWorkItem = workItem
                        print("[Swift] No bookmarks found. Waiting 1.0s for render stabilization before capturing initial keyframe...")
                        
                        // Show the waiting indicator immediately (Main Thread safe)
                        self.parent.isWaitingForInitialCapture = true
                        
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
                    } else {
                        // Already has bookmarks. Enable auto-save after a short delay (1.0s) for overall layout stabilization.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let self = self else { return }
                            self.parent.autoSaveEnabled = true
                            print("[Swift] Auto-save feature enabled (model already has bookmarks).")
                        }
                    }
                }
            }

            if message.name == "playbackProgress", let body = message.body as? [String: Any] {
                // プレビュー再生中の SwiftUI 再描画ストーム（メインスレッドスタック/FPS低下）を防ぐため、
                // ビデオ書き出し時のみ exportProgress をメインスレッドに反映する
                if self.parent.isExportingVideo {
                    if let t = toDouble(body["t"]) {
                        DispatchQueue.main.async {
                            self.parent.exportProgress = t
                        }
                    }
                }
            }

            if message.name == "jsLog" {
                let logMsg = "[JS] \(message.body)"
                print(logMsg)
                
                let logPath = "/Users/okano/Desktop/DEV/SplatStereo/app_run.log"
                let logLine = "\(logMsg)\n"
                if let fileHandle = FileHandle(forWritingAtPath: logPath) {
                    fileHandle.seekToEndOfFile()
                    if let data = logLine.data(using: .utf8) {
                        fileHandle.write(data)
                    }
                    fileHandle.closeFile()
                } else {
                    try? logLine.write(toFile: logPath, atomically: true, encoding: .utf8)
                }
            }

            if message.name == "playbackFinished" {
                DispatchQueue.main.async {
                    self.parent.isPreviewing = false
                }
            }
            
            if message.name == "frameReady", let body = message.body as? [String: Any] {
                // Diagnostic logging for export progress
                if let t = toDouble(body["t"]) {
                    let progressPct = Int(t * 100)
                    if progressPct % 10 == 0 || progressPct < 5 { // Log start and every 10%
                        print("[Swift] Frame captured at t=\(String(format: "%.3f", t)) (\(progressPct)%)")
                    }
                }

                // Check for JS-side errors
                if let error = body["error"] as? String {
                    print("[Swift] ERROR in JS frame generation: \(error)")
                    // We still notify onFrameCaptured with nil perhaps, or just let it stall for now?
                    // Better to send a dummy blank frame to keep the video writer moving if possible, 
                    // but for now, letting the print guide the dev is a good start.
                }

                // If spatial video base64 data is present, decode both eyes and trigger notification
                if let leftBase64 = body["left"] as? String,
                   let rightBase64 = body["right"] as? String {
                    if let leftImage = parent.imageFromDataURL(leftBase64),
                       let rightImage = parent.imageFromDataURL(rightBase64) {
                        NotificationCenter.default.post(name: NSNotification.Name("SpatialFrameCaptured"), object: [leftImage, rightImage])
                        return
                    }
                }

                // If Base64 data is present, use it directly (Flicker-free path)
                if let dataURL = body["data"] as? String {
                    if let image = parent.imageFromDataURL(dataURL) {
                        parent.onFrameCaptured?(image)
                        return
                    }
                }
                
                // Fallback to takeSnapshot if data is missing or invalid
                if let webView = message.webView {
                    print("[Swift] WARN: frameReady missing data, falling back to takeSnapshot")
                    
                    // DEFENSIVE: Verify geometry before snapshotting to avoid "Invalid view geometry" crashes
                    if webView.frame.width < 1.0 || webView.frame.height < 1.0 {
                        print("[Swift] ERROR: Invalid WebView geometry for capture: \(webView.frame.width)x\(webView.frame.height). Skipping frame.")
                        // Don't retry immediately to avoid infinite loop of console noise
                        return
                    }

                    webView.takeSnapshot(with: nil) { [weak self] image, error in
                        if let error = error {
                            print("[Swift] ERROR: Snapshot failed: \(error.localizedDescription). Retrying...")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                 self?.parent.exportFrameSignal += 1
                            }
                            return
                        }
                        if let image = image {
                            self?.parent.onFrameCaptured?(image)
                        }
                    }
                }
            }
            
            if message.name == "bookmarkReady", let body = message.body as? [String: Any] {
                // Ensure this capture belongs to the CURRENTLY loaded model session.
                // Discard any stale delayed captures from previous models or deleted projects.
                let incomingFileName = body["fileName"] as? String
                let expectedFileName = parent.url?.lastPathComponent
                print("[Swift] bookmarkReady received for file: '\(incomingFileName ?? "nil")', expected: '\(expectedFileName ?? "nil")'")
                
                if parent.url == nil {
                    print("[Swift] Discarded bookmark capture because no model is currently loaded (project reset/new project).")
                    return
                }
                
                if let incoming = incomingFileName, let expected = expectedFileName {
                    if incoming != expected {
                        print("[Swift] Discarded stale delayed bookmark capture for old model '\(incoming)' (current model is '\(expected)').")
                        return
                    }
                }
                
                let id = UUID()
                let thumbnailData: Data? = {
                    guard let dataURL = body["thumbnail"] as? String,
                          let url = URL(string: dataURL) else { return nil }
                    return try? Data(contentsOf: url)
                }()
                
                let position = body["position"] as? [Double] ?? [0,0,0]
                let target = body["target"] as? [Double] ?? [0,0,0]
                let up = body["up"] as? [Double] ?? [0,1,0]
                let fov = toDouble(body["fov"]) ?? 35.0
                let roll = toDouble(body["roll"]) ?? 0.0
                let focus = toDouble(body["focus"]) ?? 0.0
                let depth = toDouble(body["depth"]) ?? 12.0
                
                let modelOffset = toDouble(body["modelOffset"]) ?? 0.0
                let modelOffsetX = toDouble(body["modelOffsetX"]) ?? 0.0
                let modelOffsetY = toDouble(body["modelOffsetY"]) ?? 0.0
                let modelScale = toDouble(body["modelScale"]) ?? 1.0
                
                // リアルタイム陰影（ライティング）設定
                let lightingEnabled = body["lightingEnabled"] as? Bool
                let lightAzimuth = toDouble(body["lightAzimuth"])
                let lightElevation = toDouble(body["lightElevation"])
                let lightIntensity = toDouble(body["lightIntensity"])
                let ambientIntensity = toDouble(body["ambientIntensity"])
                let shadowContrast = toDouble(body["shadowContrast"])
                
                // 画像調整設定 (JSからのスケールされた値ではなくSwift側の元の調整値を直接保存)
                let restoreBlackPoint = parent.restoreBlackPoint
                let brightness = parent.brightness
                let contrast = parent.contrast
                
                let bookmark = Bookmark(
                    id: id,
                    thumbnail: thumbnailData,
                    position: position,
                    target: target,
                    up: up,
                    fov: fov,
                    roll: roll,
                    focus: focus,
                    depth: depth,
                    fps: 60,
                    modelOffset: modelOffset,
                    modelOffsetX: modelOffsetX,
                    modelOffsetY: modelOffsetY,
                    modelScale: modelScale,
                    lightingEnabled: lightingEnabled,
                    lightAzimuth: lightAzimuth,
                    lightElevation: lightElevation,
                    lightIntensity: lightIntensity,
                    ambientIntensity: ambientIntensity,
                    shadowContrast: shadowContrast,
                    restoreBlackPoint: restoreBlackPoint,
                    brightness: brightness,
                    contrast: contrast
                )
                parent.onBookmarkCaptured?(bookmark)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            print("WebView didFinishNavigation.")
            self.isPageLoaded = true
            self.isLoadingPage = false
            DispatchQueue.main.async {
                self.parent.reloadSignal = false
            }
            // Store the webView reference so plyReady handler can use it.
            // PLY injection happens in userContentController when "plyReady" is received
            // (i.e., after the ES module script has fully executed and LoadFromBase64 is defined).
            self.currentWebView = webView
        }
        
        func injectPLYData(into webView: WKWebView?) {
            guard let webView = webView else {
                print("[Swift] injectPLYData aborted: webView is nil")
                return
            }
            // Prefer pendingInjectionPath (the path captured when loadHTML() was called)
            // to avoid a race where outputPLYURL is updated BEFORE plyReady fires, causing
            // the wrong file to be injected into an already-loading page.
            let plyPath: String
            if let pending = pendingInjectionPath {
                plyPath = pending
            } else if let cached = lastInjectedPLYPath {
                plyPath = cached
            } else if let url = parent.url {
                plyPath = url.path
            } else {
                print("[Swift] injectPLYData aborted: no PLY path available")
                return
            }
            let plyURL = URL(fileURLWithPath: plyPath)
            let fileName = plyURL.lastPathComponent
            let safeFileName = fileName
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            
            // Construct ssplat:// URL for the local file
            // The SplatStereoSchemeHandler expects ssplat://host/local/<full-path>
            let ssplatURL = "ssplat://host/local\(plyPath)"
            
            print("[Swift] Injecting PLY URL: \(ssplatURL)")
            let js = """
            (function() {
                // Immediately reset and freeze any render stabilization checks on the old model
                if (typeof splatReadySent !== 'undefined') splatReadySent = true; // Set to true to block any further triggers from update()
                if (typeof activeSplatFileName !== 'undefined') activeSplatFileName = "";
                if (typeof loadCompleteTime !== 'undefined') loadCompleteTime = 0;
                
                // Now trigger the actual asynchronous model load
                if (typeof window.LoadFromURL === 'function') {
                    window.LoadFromURL('\(ssplatURL)', '\(safeFileName)');
                }
            })();
            """
            
            DispatchQueue.main.async {
                webView.evaluateJavaScript(js) { _, error in
                    if let error = error {
                        print("[Swift] LoadFromURL JS error: \(error)")
                    } else {
                        print("[Swift] LoadFromURL command injected successfully.")
                    }
                }
            }
        }
        class SaveAccessoryController: NSObject {
            weak var savePanel: NSSavePanel?
            var baseName: String
            private var popUp: NSPopUpButton?
            
            init(savePanel: NSSavePanel, baseName: String) {
                self.savePanel = savePanel
                self.baseName = baseName
                super.init()
            }
            
            var selectedIndex: Int {
                return popUp?.indexOfSelectedItem ?? 0
            }
            
            @objc func formatChanged(_ sender: NSPopUpButton) {
                guard let panel = savePanel else { return }
                
                let ext: String
                let contentType: UTType
                
                switch sender.indexOfSelectedItem {
                case 0:
                    ext = "png"
                    contentType = .png
                case 1:
                    ext = "jpg"
                    contentType = .jpeg
                case 2:
                    ext = "heic"
                    if #available(macOS 11.0, *) {
                        contentType = .heic
                    } else {
                        contentType = .png
                    }
                case 3:
                    ext = "tiff"
                    contentType = .tiff
                default:
                    ext = "png"
                    contentType = .png
                }
                
                // macOSの仕様により、NSSavePanelが表示されている最中に nameFieldStringValue を変更すると、
                // ViewBridge のレイアウトフェーズと衝突してダイアログが操作不能になる（NSViewBridgeErrorIncorrectPhase）。
                // そのため、ここでは allowedContentTypes (または allowedFileTypes) のみを設定する。
                // 拡張子はOSが自動でファイル名フィールドに反映してくれるため手動変更は不要。
                if #available(macOS 11.0, *) {
                    panel.allowedContentTypes = [contentType]
                } else {
                    panel.allowedFileTypes = [ext]
                }
            }
            
            func getView() -> NSView {
                let container = NSStackView()
                container.orientation = .horizontal
                container.spacing = 8
                container.alignment = .centerY
                
                let label = NSTextField(labelWithString: NSLocalizedString("フォーマット:", comment: "Format:"))
                label.isBordered = false
                label.drawsBackground = false
                label.isEditable = false
                container.addArrangedSubview(label)
                
                let popUpBtn = NSPopUpButton(frame: .zero, pullsDown: false)
                popUpBtn.addItems(withTitles: ["PNG", "JPEG", "HEIC", "TIFF"])
                popUpBtn.target = self
                popUpBtn.action = #selector(formatChanged(_:))
                self.popUp = popUpBtn
                container.addArrangedSubview(popUpBtn)
                
                container.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
                return container
            }
        }
        
        var saveAccessoryController: SaveAccessoryController?
        
        func promptForImageSave(url: URL?, targetWidth: Int, targetHeight: Int, nsView: WKWebView) {
            let savePanel = NSSavePanel()
            let isSpatialPhotoActive = self.parent.exportSpatialPhoto
            let isPortraitPhotoActive = self.parent.exportPortraitPhoto
            
            let baseName = AppSettings.shared.currentProjectURL?.deletingPathExtension().lastPathComponent ?? url?.deletingPathExtension().lastPathComponent ?? "capture"
            
            let suffix: String
            if isSpatialPhotoActive {
                suffix = "_spatial"
            } else if isPortraitPhotoActive {
                suffix = "_portrait"
            } else {
                let baseSuffix: String
                switch self.parent.stereoMode {
                case 0: baseSuffix = AppSettings.shared.isHalfSBS ? "_hsbs" : "_sbs"
                case 1: baseSuffix = "_lrrl"
                case 2: baseSuffix = "_ana_dubois"
                case 3: baseSuffix = "_ana_color"
                case 4: baseSuffix = "_ana_gray"
                case 5: baseSuffix = "_intl"
                default: baseSuffix = "_2d"
                }
                suffix = baseSuffix + (self.parent.isSwapped ? "_x" : "")
            }
            
            if isSpatialPhotoActive || isPortraitPhotoActive {
                if #available(macOS 11.0, *) {
                    savePanel.allowedContentTypes = [.heic]
                } else {
                    savePanel.allowedFileTypes = ["heic"]
                }
                savePanel.nameFieldStringValue = baseName + suffix + ".heic"
                self.saveAccessoryController = nil
                savePanel.accessoryView = nil
            } else {
                if #available(macOS 11.0, *) {
                    savePanel.allowedContentTypes = [.png]
                } else {
                    savePanel.allowedFileTypes = ["png"]
                }
                savePanel.nameFieldStringValue = baseName + suffix + ".png"
                
                let controller = SaveAccessoryController(savePanel: savePanel, baseName: baseName + suffix)
                self.saveAccessoryController = controller
                savePanel.accessoryView = controller.getView()
            }
            
            savePanel.begin { [weak self] response in
                // ダイアログを即座に画面から消す
                savePanel.orderOut(nil)
                Coordinator.globalIsPromptingForSave = false
                
                guard let self = self, response == .OK, let fileUrl = savePanel.url else {
                    self?.saveAccessoryController = nil
                    return
                }
                
                let formatIndex: Int
                if isSpatialPhotoActive {
                    formatIndex = 4 // 空間写真 HEIC 固定
                } else if isPortraitPhotoActive {
                    formatIndex = 5 // ポートレート写真 HEIC 固定
                } else {
                    formatIndex = self.saveAccessoryController?.selectedIndex ?? 0
                }
                self.saveAccessoryController = nil
                
                // パネルの消失アニメーションが確実に終わるのを待つため、少し長めに遅延
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if formatIndex == 4 {
                        var finalW = targetWidth
                        var finalH = targetHeight
                        
                        // 空間写真が選択された時は、立体表示方式（Side-by-Side == 0）の影響を完全にキャンセルし、
                        // すべての表示方式において全く同一 of 1眼分のアスペクト比（4K解像度：3840x2160等）に統一する
                        if self.parent.stereoMode == 0 {
                            let sbsAspect = CGFloat(targetWidth) / CGFloat(targetHeight)
                            let singleAspect = sbsAspect / 2.0 // 片目あたりの正規アスペクト比
                            
                            // 解像度設定(720p / 1080p / 2160p)に連動して1眼分の最大長辺をマッピング
                            let selectedRes = self.parent.imageExportResolution
                            let maxDimension: CGFloat
                            if selectedRes == "720p" { maxDimension = 1280 }
                            else if selectedRes == "2160p" { maxDimension = 3840 }
                            else if selectedRes == "custom" { maxDimension = CGFloat(self.parent.customExportImageLongSide) }
                            else { maxDimension = 1920 }
                            let tw: Int
                            let th: Int
                            if singleAspect >= 1.0 {
                                tw = Int(maxDimension)
                                th = Int(round(maxDimension / singleAspect))
                            } else {
                                tw = Int(round(maxDimension * singleAspect))
                                th = Int(maxDimension)
                            }
                            finalW = tw - (tw % 2)
                            finalH = th - (th % 2)
                            print("[Swift] Side-by-Side 立体表示をキャンセルし、空間写真用にアスペクト比を1眼分（\(finalW)x\(finalH)）に統一しました")
                        }
                        
                        let jsCommand = "if (typeof GetSpatialImageDataURLs === 'function') { GetSpatialImageDataURLs(\(finalW), \(finalH)) } else { null }"
                        nsView.evaluateJavaScript(jsCommand) { result, error in
                            if let jsonString = result as? String,
                               let jsonData = jsonString.data(using: .utf8),
                               let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                               let leftBase64 = dict["left"] as? String,
                               let rightBase64 = dict["right"] as? String,
                               let leftData = URL(string: leftBase64).flatMap({ try? Data(contentsOf: $0) }),
                               let rightData = URL(string: rightBase64).flatMap({ try? Data(contentsOf: $0) }),
                               let leftImage = NSImage(data: leftData)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                               let rightImage = NSImage(data: rightData)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                                
                                let fov = dict["fov"] as? Double ?? 90.0
                                let baseline = dict["baseline"] as? Double ?? 65.0
                                
                                DispatchQueue.global(qos: .userInitiated).async {
                                    let success = SpatialPhotoExporter.export(
                                        leftImage: leftImage,
                                        rightImage: rightImage,
                                        to: fileUrl,
                                        fovHorizontalDegrees: CGFloat(fov),
                                        baselineMM: CGFloat(baseline),
                                        disparityAdjustment: 0.0
                                    )
                                    if !success {
                                        print("[Swift] Spatial Photo Export Failed")
                                    }
                                }
                            } else {
                                print("[Swift] Failed to get spatial image data")
                            }
                        }
                    } else if formatIndex == 5 {
                        var finalW = targetWidth
                        var finalH = targetHeight
                        
                        // ポートレート写真が選択された時も、立体表示方式（Side-by-Side == 0）の影響を完全にキャンセルし、
                        // すべての表示方式において全く同一の1眼分のアスペクト比に統一する
                        if self.parent.stereoMode == 0 {
                            let sbsAspect = CGFloat(targetWidth) / CGFloat(targetHeight)
                            let singleAspect = sbsAspect / 2.0
                            
                            let selectedRes = self.parent.imageExportResolution
                            let maxDimension: CGFloat
                            if selectedRes == "720p" { maxDimension = 1280 }
                            else if selectedRes == "2160p" { maxDimension = 3840 }
                            else if selectedRes == "custom" { maxDimension = CGFloat(self.parent.customExportImageLongSide) }
                            else { maxDimension = 1920 }
                            let tw: Int
                            let th: Int
                            if singleAspect >= 1.0 {
                                tw = Int(maxDimension)
                                th = Int(round(maxDimension / singleAspect))
                            } else {
                                tw = Int(round(maxDimension * singleAspect))
                                th = Int(maxDimension)
                            }
                            finalW = tw - (tw % 2)
                            finalH = th - (th % 2)
                            print("[Swift] Side-by-Side 立体表示をキャンセルし、ポートレート写真用にアスペクト比を1眼分（\(finalW)x\(finalH)）に統一しました")
                        }
                        
                        let jsCommand = "if (typeof GetPortraitImageDataURLs === 'function') { GetPortraitImageDataURLs(\(finalW), \(finalH)) } else { null }"
                        nsView.evaluateJavaScript(jsCommand) { result, error in
                            if let jsonString = result as? String,
                               let jsonData = jsonString.data(using: .utf8),
                               let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                               let colorBase64 = dict["color"] as? String,
                               let depthBase64 = dict["depth"] as? String,
                               let colorData = URL(string: colorBase64).flatMap({ try? Data(contentsOf: $0) }),
                               let depthData = URL(string: depthBase64).flatMap({ try? Data(contentsOf: $0) }),
                               let colorImage = NSImage(data: colorData)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                               let depthImage = NSImage(data: depthData)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                                
                                DispatchQueue.global(qos: .userInitiated).async {
                                    let success = PortraitPhotoExporter.export(
                                        colorImage: colorImage,
                                        depthImage: depthImage,
                                        to: fileUrl
                                    )
                                    if !success {
                                        print("[Swift] Portrait Photo Export Failed")
                                    } else {
                                        print("[Swift-Save] ✅ ポートレート写真保存成功: \(fileUrl.path)")
                                    }
                                }
                            } else {
                                print("[Swift] Failed to get portrait image data")
                            }
                        }
                    } else {
                        let jsCommand = "if (typeof GetImageDataURL === 'function') { GetImageDataURL(\(targetWidth), \(targetHeight)) } else { null }"
                        
                        nsView.evaluateJavaScript(jsCommand) { result, error in
                            if let dataURL = result as? String,
                               let urlData = URL(string: dataURL),
                               let data = try? Data(contentsOf: urlData),
                               let image = NSImage(data: data) {
                                self.processAndSaveImage(image, to: fileUrl, formatIndex: formatIndex)
                            } else {
                                nsView.takeSnapshot(with: nil) { snapshotImage, error in
                                    if let image = snapshotImage {
                                        self.processAndSaveImage(image, to: fileUrl, formatIndex: formatIndex)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        
        func processAndSaveImage(_ image: NSImage, to fileUrl: URL, formatIndex: Int) {
            guard let tiffData = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiffData) else { return }
            
            var dataToWrite: Data? = nil
            
            switch formatIndex {
                case 0:
                    dataToWrite = bitmap.representation(using: .png, properties: [:])
                case 1:
                    dataToWrite = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 1.0])
                case 2:
                    guard let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 1.0]),
                          let opaqueBitmap = NSBitmapImageRep(data: jpegData),
                          let cgImage = opaqueBitmap.cgImage else { return }
                    
                    let mutableData = NSMutableData()
                    if let destination = CGImageDestinationCreateWithData(mutableData, UTType.heic.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(destination, cgImage, nil)
                        if CGImageDestinationFinalize(destination) {
                            dataToWrite = mutableData as Data
                        }
                    }
                case 3:
                    dataToWrite = bitmap.representation(using: .tiff, properties: [:])
                default:
                    dataToWrite = bitmap.representation(using: .png, properties: [:])
                }
            
            if let data = dataToWrite {
                do {
                    try data.write(to: fileUrl)
                    print("[Swift-Save] ✅ ファイル保存成功: \(fileUrl.path)")
                } catch {
                    print("[Swift-Save] ❌ ファイル保存エラー: \(error)")
                }
            } else {
                print("[Swift-Save] ❌ 保存するデータが生成されませんでした (dataToWrite is nil)")
            }
        }
    }
    
    fileprivate func imageFromDataURL(_ dataURL: String) -> NSImage? {
        guard let url = URL(string: dataURL),
              let data = try? Data(contentsOf: url) else { return nil }
        return NSImage(data: data)
    }

    func setStereoBorder(nsView: WKWebView, size: Double, hex: String) {
        nsView.evaluateJavaScript("if (typeof SetStereoBorderFromNative === 'function') { SetStereoBorderFromNative(\(size), '\(hex)') }")
    }
}

class SplatStereoSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "SplatStereoScheme", code: -1, userInfo: nil))
            return
        }
        
        // All resources are served from the SAME host (ssplat://host) to satisfy Same-Origin Policy.
        // Path routing:
        //   /bundle/<filename>  → App Bundle resource
        //   /local/<full-path>  → Local filesystem file
        let path = url.path  // e.g. "/bundle/gaus3d.html" or "/local/Users/okano/.../file.ply"
        
        if path.hasPrefix("/bundle/") {
            let fileName = String(path.dropFirst("/bundle/".count))
            let components = fileName.components(separatedBy: "/").last ?? fileName

            if let resourceDir = Bundle.main.resourceURL {
                let fileURL = resourceDir.appendingPathComponent(components)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    serveFileAsync(at: fileURL, requestURL: url, to: urlSchemeTask)
                } else {
                    print("[SchemeHandler] BUNDLE 404: \(components) at \(fileURL.path)")
                    urlSchemeTask.didFailWithError(NSError(domain: "SplatStereoScheme", code: 404, userInfo: [NSLocalizedDescriptionKey: "Resource not found in bundle: \(components)"]))
                }
            } else {
                urlSchemeTask.didFailWithError(NSError(domain: "SplatStereoScheme", code: 500, userInfo: [NSLocalizedDescriptionKey: "Bundle resourceURL not available"]))
            }
        } else if path.hasPrefix("/local/") {
            let filePath = "/" + String(path.dropFirst("/local/".count))
            let fileURL = URL(fileURLWithPath: filePath)
            serveFileAsync(at: fileURL, requestURL: url, to: urlSchemeTask, needsSecurityScope: true)
        } else {
            urlSchemeTask.didFailWithError(NSError(domain: "SplatStereoScheme", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid path prefix: \(path)"]))
        }
    }
    
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Track cancellation via the task's own validity – WebKit will reject
        // any didReceive/didFinish calls on a stopped task, so we let that
        // happen naturally; no state to clean up here.
    }
    
    /// Serves a file asynchronously on a background thread to avoid blocking
    /// the main thread (which would starve WebKit's IPC and cause
    /// WebProcessProxy::didBecomeUnresponsive for large PLY files).
    private func serveFileAsync(at fileURL: URL,
                                requestURL: URL,
                                to task: WKURLSchemeTask,
                                needsSecurityScope: Bool = false) {
        // Capture the task reference; WKURLSchemeTask is reference-counted.
        // Reading starts on a high-priority background queue.
        DispatchQueue.global(qos: .userInitiated).async {
            autoreleasepool {
                print("[SchemeHandler] Serving (async): \(fileURL.path)")

                let accessed = needsSecurityScope && fileURL.startAccessingSecurityScopedResource()
                defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

                do {
                    // .mappedIfSafe = memory-map for large files; avoids full RAM copy
                    let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                    let mimeType = self.getMimeType(for: fileURL)

                    let headers: [String: String] = [
                        "Content-Type": mimeType,
                        "Content-Length": "\(data.count)",
                        "Access-Control-Allow-Origin": "*",
                        "Cache-Control": "no-cache"
                    ]

                    let response = HTTPURLResponse(
                        url: requestURL,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: headers
                    )!

                    // WKURLSchemeTask is thread-safe; deliver response inline.
                    task.didReceive(response)
                    task.didReceive(data)
                    task.didFinish()
                    print("[SchemeHandler] Served \(data.count) bytes (\(mimeType)): \(fileURL.lastPathComponent)")
                } catch {
                    print("[SchemeHandler] ERROR reading \(fileURL.path): \(error)")
                    // Best-effort error response – task may already be stopped.
                    if let errResponse = HTTPURLResponse(url: requestURL, statusCode: 500,
                                                         httpVersion: "HTTP/1.1", headerFields: nil) {
                        task.didReceive(errResponse)
                        task.didFinish()
                    }
                }
            }
        }
    }
    
    private func getMimeType(for url: URL) -> String {
        let pathExtension = url.pathExtension.lowercased()
        switch pathExtension {
        case "html": return "text/html; charset=utf-8"
        case "js":   return "text/javascript; charset=utf-8"
        case "css":  return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "ply", "spz", "splat", "ksplat": return "application/octet-stream"
        default:
            if let type = UTType(filenameExtension: pathExtension) {
                return type.preferredMIMEType ?? "application/octet-stream"
            }
            return "application/octet-stream"
        }
    }
}
