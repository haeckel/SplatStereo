import SwiftUI
import StereoStudioCore
import AppKit
import UniformTypeIdentifiers
import Combine

class AppDelegate: NSObject, NSApplicationDelegate {
    fileprivate static let isRunningUnitTests: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.isRunningUnitTests {
            return
        }
        // Force Dark Mode appearance for the entire application (including dialogs and system views)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        
        // Disable automatic window restoration
        NSApplication.shared.isAutomaticCustomizeTouchBarMenuItemEnabled = false
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        
        // Reset lightingEnabled to false once for migration to the new default
        if !UserDefaults.standard.bool(forKey: "didMigrateLightingDefaultFalse_v3") {
            UserDefaults.standard.set(false, forKey: "lightingEnabled")
            UserDefaults.standard.set(true, forKey: "didMigrateLightingDefaultFalse_v3")
        }
        
        // Reset lighting defaults once for migration to the balanced defaults (v8)
        if !UserDefaults.standard.bool(forKey: "didMigrateLightingBalancedDefaults_v8") {
            UserDefaults.standard.set(2.10, forKey: "lightIntensity")
            UserDefaults.standard.set(2.20, forKey: "ambientIntensity")
            UserDefaults.standard.set(true, forKey: "didMigrateLightingBalancedDefaults_v8")
        }

        // Set useMetalRenderer to true by default
        if !UserDefaults.standard.bool(forKey: "didMigrateMetalRendererDefaultTrue_v2") {
            UserDefaults.standard.set(true, forKey: "useMetalRenderer")
            UserDefaults.standard.set(true, forKey: "didMigrateMetalRendererDefaultTrue_v2")
        }
        
        // メニューバー展開時（ユーザーがメニューをクリックした時）にUndo/Redo状態を同期
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            AppSettings.shared.updateUndoRedoState(from: NSApp.keyWindow?.undoManager)
        }
    }
    
    func applicationWillFinishLaunching(_ notification: Notification) {}

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if Self.isRunningUnitTests {
            return
        }
        print("[Swift] applicationWillTerminate: Triggering GPU cleanup...")
        // Notify Coordinator to call CleanupEngine() + load about:blank
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.isRunningUnitTests {
            return .terminateNow
        }
        // Unsaved-project guard
        if AppSettings.shared.isDirty && AppSettings.shared.isModelLoaded {
            NotificationCenter.default.post(name: NSNotification.Name("TriggerQuitCheck"), object: nil)
            return .terminateCancel
        }

        // Fire GPU cleanup first (Coordinator observes willTerminateNotification)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        // Give WebKit + HydraRenderingService ~0.5 s to flush Metal buffers.
        // Use terminateLater so the run loop keeps spinning during the wait.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

class MenuModel: ObservableObject {
    @Published var isModelLoaded: Bool = false
    @Published var isModelFileMissing: Bool = false
    @Published var isModelLoading: Bool = false
    @Published var hasBookmarks: Bool = false
    @Published var isProjectActive: Bool = false
    @Published var isDirty: Bool = false
    @Published var stereoMode: Int = 4
    @Published var displayMode: Int = 0
    @Published var isShowingTimeline: Bool = true
    @Published var isSwapped: Bool = false
    @Published var isShowingInspector: Bool = true
    @Published var isPreviewing: Bool = false
    @Published var isExportingVideo: Bool = false
    @Published var isExporting3DGS: Bool = false
    @Published var isGenerating3DGS: Bool = false
    @Published var isBatchProcessing: Bool = false
    @Published var canUndo: Bool = false
    @Published var canRedo: Bool = false
    
    private var cancellables = Set<AnyCancellable>()
    
    init() {
        if AppDelegate.isRunningUnitTests {
            return
        }
        let settings = AppSettings.shared
        
        settings.$isModelLoaded
            .removeDuplicates()
            .assign(to: &$isModelLoaded)
            
        settings.$isModelFileMissing
            .removeDuplicates()
            .assign(to: &$isModelFileMissing)

        settings.$isDirty
            .removeDuplicates()
            .assign(to: &$isDirty)

        settings.$isModelLoading
            .removeDuplicates()
            .assign(to: &$isModelLoading)
            
        settings.$hasBookmarks
            .removeDuplicates()
            .assign(to: &$hasBookmarks)
        
        Publishers.CombineLatest(settings.$isModelLoaded, settings.$hasBookmarks)
            .map { $0 && $1 }
            .removeDuplicates()
            .assign(to: &$isProjectActive)
            
        settings.$stereoMode
            .removeDuplicates()
            .assign(to: &$stereoMode)
            
        settings.$displayMode
            .removeDuplicates()
            .assign(to: &$displayMode)
            
        settings.$isShowingTimeline
            .removeDuplicates()
            .assign(to: &$isShowingTimeline)
            
        settings.$isSwapped
            .removeDuplicates()
            .assign(to: &$isSwapped)
            
        settings.$isShowingInspector
            .removeDuplicates()
            .assign(to: &$isShowingInspector)
            
        settings.$isPreviewing
            .removeDuplicates()
            .assign(to: &$isPreviewing)
            
        settings.$isExportingVideo
            .removeDuplicates()
            .assign(to: &$isExportingVideo)
            
        settings.$isExporting3DGS
            .removeDuplicates()
            .assign(to: &$isExporting3DGS)
            
        settings.$isGenerating3DGS
            .removeDuplicates()
            .assign(to: &$isGenerating3DGS)
            
        settings.$isBatchProcessing
            .removeDuplicates()
            .assign(to: &$isBatchProcessing)
            
        settings.$canUndo
            .removeDuplicates()
            .assign(to: &$canUndo)
            
        settings.$canRedo
            .removeDuplicates()
            .assign(to: &$canRedo)
    }
}

@main
struct SplatStereoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var menuModel = MenuModel()
    @Environment(\.openWindow) private var openWindow

    init() {
        if !AppDelegate.isRunningUnitTests {
            // Disable automatic window tabbing (tab bar)
            NSWindow.allowsAutomaticWindowTabbing = false
            UpdateManager.shared.configure(brand: .splatStereo)
        }
    }
    
    var body: some Scene {
        Window("SplatStereo", id: "main") {
            if AppDelegate.isRunningUnitTests {
                EmptyView()
            } else {
                ContentView()
                    .preferredColorScheme(.dark)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1024, height: 720)

        WindowGroup("SplatStereo Help", id: "help") {
            let isJapanese = StudioDocumentationSupport.prefersJapanese()
            HelpView(isJapanese: isJapanese, fallbackAppName: "SplatStereo")
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 800, height: 600)
        .handlesExternalEvents(matching: [])

        Window("About SplatStereo", id: "about") {
            AboutView(brand: .splatStereo)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 520, height: 380)

        Settings {
            AppSettingsView()
                .preferredColorScheme(.dark)
        }

        .commands {
            Group {
                CommandGroup(replacing: .appInfo) {
                    Button("menu_about") {
                        openWindow(id: "about")
                    }
                    Button("menu_check_for_updates") {
                        UpdateManager.shared.checkForUpdates(isUserInitiated: true)
                    }
                }
                
                CommandGroup(replacing: .undoRedo) {
                Button("menu_undo") {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!menuModel.canUndo || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_redo") {
                    NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!menuModel.canRedo || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
            }
            
            CommandGroup(replacing: .pasteboard) {
                Button("menu_cut") {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_copy") {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_paste") {
                    NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("v", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_delete") {
                    NSApp.sendAction(#selector(NSText.delete(_:)), to: nil, from: nil)
                }
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Divider()
                
                Button("menu_select_all") {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
            }
            
            CommandGroup(replacing: .newItem) {
                Button("menu_new_project") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerNewProject"), object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_load_project") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerLoadProject"), object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Divider()
                
                Button("menu_generate_3dgs") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerGeneration"), object: nil)
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(menuModel.isModelLoaded || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_open_3dgs") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerOpen"), object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(menuModel.isModelLoaded || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_batch_generate") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerBatch"), object: nil)
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
            }
            
            CommandGroup(replacing: .saveItem) {
                Button("menu_save_project") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerSaveProject"), object: nil)
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!menuModel.isProjectActive || !menuModel.isDirty || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_save_project_as") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerSaveProjectAs"), object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_save_project_copy") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerSaveProjectCopy"), object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_revert_project") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerRevertProject"), object: nil)
                }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(0xF70F)!)), modifiers: [])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
            }
            
            CommandGroup(after: .importExport) {
                Button("menu_export_video") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerExport"), object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || menuModel.isModelFileMissing)
                
                Button("menu_export_selected_video") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerExportSelected"), object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || menuModel.isModelFileMissing)
                
                Button("menu_save_snapshot") {
                    NotificationCenter.default.post(name: NSNotification.Name("SaveImage"), object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || menuModel.isModelFileMissing)
                
                Divider()
                
                Button("menu_export_3dgs") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerExport3DGS"), object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(!menuModel.isModelLoaded || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isExporting3DGS || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || menuModel.isModelFileMissing)
            }
            
            }
            
            Group {
                CommandGroup(replacing: .windowSize) { }
            CommandGroup(replacing: .textEditing) { }
            
            CommandGroup(after: .sidebar) {
                Toggle("show_timeline", isOn: Binding(
                    get: { menuModel.isShowingTimeline },
                    set: { AppSettings.shared.isShowingTimeline = $0 }
                ))
                .keyboardShortcut("t", modifiers: [])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Divider()
                
                Button("menu_zoom_in") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerZoomIn"), object: nil)
                }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Button("menu_zoom_out") {
                    NotificationCenter.default.post(name: NSNotification.Name("TriggerZoomOut"), object: nil)
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Divider()
                
                Menu(String(localized: "menu_navigation")) {
                    Button("menu_navigate_viewer") {
                        NotificationCenter.default.post(name: NSNotification.Name("NavigateViewer"), object: nil)
                    }
                    .keyboardShortcut("1", modifiers: .command)
                    
                    Button("menu_navigate_keyframe") {
                        NotificationCenter.default.post(name: NSNotification.Name("NavigateKeyframe"), object: nil)
                    }
                    .keyboardShortcut("2", modifiers: .command)
                    
                    Button("menu_navigate_video") {
                        NotificationCenter.default.post(name: NSNotification.Name("NavigateVideo"), object: nil)
                    }
                    .keyboardShortcut("3", modifiers: .command)

                    Button("menu_navigate_stereo") {
                        NotificationCenter.default.post(name: NSNotification.Name("NavigateStereo"), object: nil)
                    }
                    .keyboardShortcut("4", modifiers: .command)

                    Button("menu_navigate_image") {
                        NotificationCenter.default.post(name: NSNotification.Name("NavigateImage"), object: nil)
                    }
                    .keyboardShortcut("5", modifiers: .command)

                    Divider()

                    Button("menu_show_all") {
                        NotificationCenter.default.post(name: NSNotification.Name("NavigateAll"), object: nil)
                    }
                    .keyboardShortcut("0", modifiers: .command)

                    Button("menu_collapse_all") {
                        NotificationCenter.default.post(name: NSNotification.Name("CollapseAll"), object: nil)
                    }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                }
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Divider()
                
                
                Picker(String(localized: "stereo_mode"), selection: Binding(
                    get: { menuModel.stereoMode },
                    set: { AppSettings.shared.stereoMode = $0 }
                )) {
                    Text("stereo_sbs").tag(0)
                    Text("stereo_lrrl").tag(1)
                    Text("stereo_dubois").tag(2)
                    Text("stereo_color_anaglyph").tag(3)
                    Text("stereo_gray_anaglyph").tag(4)
                    Text("stereo_interlaced").tag(5)
                    Text("stereo_2d").tag(6)
                }
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Picker(String(localized: "aspect_ratio"), selection: Binding(
                    get: { menuModel.displayMode },
                    set: { AppSettings.shared.displayMode = $0 }
                )) {
                    Text("aspect_native").tag(0)
                    Text("aspect_16_9").tag(1)
                    Text("aspect_4_3").tag(2)
                    Text("aspect_1_1").tag(3)
                    Text("aspect_5_6").tag(4)
                    Text("aspect_9_16").tag(6)
                    Text("aspect_custom").tag(5)
                }
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                
                Divider()
                
                Toggle("menu_swap_lr", isOn: Binding(
                    get: { menuModel.isSwapped },
                    set: { AppSettings.shared.isSwapped = $0 }
                ))
                .keyboardShortcut("x", modifiers: [])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || (menuModel.stereoMode != 0 && menuModel.stereoMode != 1 && menuModel.stereoMode != 5))
                
                Button("menu_cycle_stereo_mode") {
                    let current = AppSettings.shared.stereoMode
                    let next = (current + 1) % 7
                    AppSettings.shared.stereoMode = next
                }
                .keyboardShortcut("s", modifiers: [])
                .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
            }
                
                CommandMenu(String(localized: "menu_controls")) {
                    Button("menu_increase_focus") {
                        AppSettings.shared.stereoPopOutRatio = min(1.75, AppSettings.shared.stereoPopOutRatio + 0.01)
                    }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_decrease_focus") {
                        AppSettings.shared.stereoPopOutRatio = max(-0.25, AppSettings.shared.stereoPopOutRatio - 0.01)
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_increase_depth") {
                        AppSettings.shared.depth = min(200, AppSettings.shared.depth + 5)
                    }
                    .keyboardShortcut("]", modifiers: [.command, .option])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_decrease_depth") {
                        AppSettings.shared.depth = max(0, AppSettings.shared.depth - 5)
                    }
                    .keyboardShortcut("[", modifiers: [.command, .option])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_increase_model_offset") {
                        AppSettings.shared.modelOffset = min(10.0, AppSettings.shared.modelOffset + 0.1)
                    }
                    .keyboardShortcut("]", modifiers: [.command, .control])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_decrease_model_offset") {
                        AppSettings.shared.modelOffset = max(-10.0, AppSettings.shared.modelOffset - 0.1)
                    }
                    .keyboardShortcut("[", modifiers: [.command, .control])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                }
                
                CommandMenu(String(localized: "menu_playback")) {
                    Button("menu_toggle_preview") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerPreview"), object: nil)
                    }
                    .keyboardShortcut("p", modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || menuModel.isModelFileMissing)
                    
                    Button("menu_preview_selected") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerPreviewSelected"), object: nil)
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading || menuModel.isModelFileMissing)
                    
                    Button("menu_stop_preview") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerStopPreview"), object: nil)
                    }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelFileMissing)
                }
                
                CommandMenu(String(localized: "menu_keyframe")) {
                    Button("menu_add_keyframe") {
                        NotificationCenter.default.post(name: NSNotification.Name("AddKeyframe"), object: nil)
                    }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(!menuModel.isModelLoaded || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_duplicate_keyframe") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerDuplicateKeyframe"), object: nil)
                    }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_update_keyframe") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerUpdateKeyframe"), object: nil)
                    }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Divider()
                    
                    Button("menu_prev_keyframe") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerPrevKeyframe"), object: nil)
                    }
                    .keyboardShortcut(.leftArrow, modifiers: .option)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_next_keyframe") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerNextKeyframe"), object: nil)
                    }
                    .keyboardShortcut(.rightArrow, modifiers: .option)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Divider()
                    
                    Button("menu_increase_duration") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerIncreaseDuration"), object: nil)
                    }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_decrease_duration") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerDecreaseDuration"), object: nil)
                    }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_increase_wait") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerIncreaseWait"), object: nil)
                    }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_decrease_wait") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerDecreaseWait"), object: nil)
                    }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Divider()
                    
                    Button("menu_copy_timing") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerCopyTiming"), object: nil)
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_paste_timing") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerPasteTiming"), object: nil)
                    }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Divider()
                    
                    Button("menu_copy_studio_preset") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerCopyStudioPreset"), object: nil)
                    }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Button("menu_paste_studio_preset") {
                        NotificationCenter.default.post(name: NSNotification.Name("TriggerPasteStudioPreset"), object: nil)
                    }
                    .keyboardShortcut("v", modifiers: [.command, .option])
                    .disabled(!menuModel.isProjectActive || menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                }
                
                CommandGroup(replacing: .help) {
                    Button("menu_help") {
                        openWindow(id: "help")
                    }
                    .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    Button("menu_online_manual") {
                        let isJa = StudioDocumentationSupport.prefersJapanese()
                        if let url = StudioDocumentationSupport.onlineManualURL(forAppName: "SplatStereo", isJapanese: isJa) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                    
                    Divider()
                    
                    Button("menu_check_for_updates") {
                        UpdateManager.shared.checkForUpdates(isUserInitiated: true)
                    }
                    .disabled(menuModel.isPreviewing || menuModel.isExportingVideo || menuModel.isGenerating3DGS || menuModel.isBatchProcessing || menuModel.isModelLoading)
                }
            }
        }
    }
}

struct AppSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var downloader = ModelDownloader()
    @State private var isLicenseAgreed: Bool = false
    
    var body: some View {
        TabView {
            // General Tab
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("表示文字サイズを拡大", isOn: $settings.useLargeTextMode)
                        .font(.system(.headline, design: .rounded))
                        .tint(.palestineGreen)
                    
                    Text("老眼や視覚サポートが必要な方向けに、インスペクターを含むUI全体の文字サイズを拡大します。")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundColor(.secondary)
                        
                    Divider()
                        .padding(.vertical, 4)

                    Text("zoom_sensitivity_label \(settings.zoomSensitivity, specifier: "%.1f")")
                        .font(.system(.headline, design: .rounded))
                    
                    Slider(value: $settings.zoomSensitivity, in: 0.1...2.0, step: 0.1)
                        .tint(.palestineGreen)
                    
                    Text("zoom_sensitivity_description")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundColor(.secondary)
                        
                    Divider()
                        .padding(.vertical, 4)
                        
                    Toggle(String(localized: "show_fps_label"), isOn: $settings.showFPS)
                        .font(.system(.headline, design: .rounded))
                        .tint(.palestineGreen)
                        
                    Text("show_fps_description")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundColor(.secondary)
                        
                    Divider()
                        .padding(.vertical, 4)
                        
                    Toggle("Metal レンダラーを使用 (推奨・高画質ネイティブ)", isOn: $settings.useMetalRenderer)
                        .font(.system(.headline, design: .rounded))
                        .tint(.palestineGreen)
                    
                    Text("Apple Silicon GPU で直接ラスタライズを行う高速・低負荷な Metal ネイティブ描画をデフォルトで使用します。オフにすると従来の WebGL 2.0 レンダラーに切り替わります。")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        
                    Divider()
                        .padding(.vertical, 4)
                        
                    VStack(alignment: .leading, spacing: 8) {
                        (Text("preview_resolution_label") + Text(": (\(settings.previewResolutionScale * 100, specifier: "%.0f")%)"))
                            .font(.system(.headline, design: .rounded))
                            
                        Picker("", selection: $settings.previewResolutionScale) {
                            Text("preview_res_high").tag(1.0)
                            Text("preview_res_medium").tag(0.75)
                            Text("preview_res_low").tag(0.5)
                            Text("preview_res_vlow").tag(0.25)
                        }
                        .pickerStyle(.segmented)
                        
                        Text("preview_resolution_description")
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()
                        .padding(.vertical, 4)

                    Toggle(String(localized: "embed_source_image_label", defaultValue: "プロジェクトファイルに元画像を同梱"), isOn: $settings.embedSourceImageInProject)
                        .font(.system(.headline, design: .rounded))
                        .tint(.palestineGreen)

                    Text(String(localized: "embed_source_image_description_splat", defaultValue: "画像から 3DGS を生成したプロジェクト (.ssplat) を保存する際、元画像データを内部にコピーして保存します。元の .ply ファイルが見つからない場合でも、同梱された元画像から再生成できます。（外部の .ply を直接開いた場合は同梱されません）"))
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
            }
            .tabItem {
                Label("settings_general", systemImage: "gearshape")
            }
            
            // AI Model Tab
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                            Image(systemName: "cpu")
                                .font(.title2)
                                .foregroundColor(.palestineGreen)
                                .frame(width: 32)
                            
                            VStack(alignment: .leading, spacing: 2) {
                                Text("settings_model")
                                    .font(.headline)
                                
                                let modelExists = !settings.modelPath.isEmpty && FileManager.default.fileExists(atPath: settings.modelPath)
                                Text(modelExists ? "model_installed" : "model_not_installed")
                                    .font(.subheadline.bold())
                                    .foregroundColor(modelExists ? .palestineGreen : .palestineRed)
                            }
                        }
                        
                        Text("model_description")
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        
                        Divider()
                        
                        // Manual Path Selection
                        VStack(alignment: .leading, spacing: 10) {
                            Label("model_path", systemImage: "folder.fill")
                                .font(.system(.subheadline, design: .rounded).bold())
                            
                            HStack(spacing: 12) {
                                HStack {
                                    Image(systemName: "doc.text.fill")
                                        .foregroundColor(.blue.opacity(0.7))
                                    
                                    Text(settings.modelPath.isEmpty ? String(localized: "not_selected") : URL(fileURLWithPath: settings.modelPath).lastPathComponent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .font(.system(.subheadline, design: .rounded))
                                        .foregroundColor(settings.modelPath.isEmpty ? .secondary : .blue)
                                        .fontWeight(.medium)
                                    
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.05), lineWidth: 1))
                                
                                Button(action: { selectModel() }) {
                                    Text("select_button")
                                        .font(.system(.subheadline, design: .rounded).bold())
                                        .padding(.horizontal, 12)
                                        .frame(height: 38)
                                }
                                .buttonStyle(.bordered)
                            }
                            
                            if !settings.modelPath.isEmpty {
                                Button(action: {
                                    let url = URL(fileURLWithPath: settings.modelPath)
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
                                }) {
                                    Label("reveal_in_finder", systemImage: "magnifyingglass")
                                        .font(.system(.subheadline, design: .rounded))
                                }
                                .buttonStyle(.plain)
                                .foregroundColor(.secondary)
                                .padding(.leading, 4)
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.05)))
                        
                        Divider()
                        
                        // Memory Management
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(String(localized: "release_models_after_generation_label"), isOn: $settings.releaseAIModelsAfterGeneration)
                                .font(.system(.headline, design: .rounded))
                                .tint(.palestineGreen)
                            
                            Text("release_models_after_generation_description")
                                .font(.system(.subheadline, design: .rounded))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            
                            Button(action: {
                                NotificationCenter.default.post(name: NSNotification.Name("ReleaseAIModelsRequested"), object: nil)
                            }) {
                                Label(String(localized: "release_models_now_button"), systemImage: "arrow.counterclockwise.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 4)
                        }
                        
                        Divider()
                        
                        // Download Section
                        let modelExists = !settings.modelPath.isEmpty && FileManager.default.fileExists(atPath: settings.modelPath)
                        
                        if downloader.isDownloading {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(downloader.statusMessage)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f%%", downloader.progress * 100))
                                        .font(.subheadline.monospacedDigit().bold())
                                        .foregroundColor(.palestineGreen)
                                }
                                
                                ProgressView(value: downloader.progress)
                                    .progressViewStyle(.linear)
                                    .tint(.palestineGreen)
                            }
                        } else {
                            // License & Disclaimer Notice Block
                            VStack(alignment: .leading, spacing: 8) {
                                Text("settings_license_title")
                                    .font(.system(.subheadline, design: .rounded).bold())
                                    .foregroundColor(.palestineRed)
                                
                                Text("settings_license_description")
                                    .font(.system(.caption, design: .rounded))
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                
                                Toggle(isOn: $isLicenseAgreed) {
                                    Text("settings_license_agree_toggle")
                                        .font(.system(.subheadline, design: .rounded).bold())
                                }
                                .toggleStyle(.checkbox)
                                .tint(.palestineGreen)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.palestineRed.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.palestineRed.opacity(0.15), lineWidth: 1))
                            .padding(.bottom, 4)

                            if modelExists {
                                Button(action: {
                                    downloader.downloadModel { path in
                                        settings.modelPath = path
                                    }
                                }) {
                                    Label("reinstall_model_btn", systemImage: "arrow.clockwise.circle")
                                        .font(.system(.subheadline, design: .rounded).bold())
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 38)
                                }
                                .buttonStyle(.bordered)
                                .tint(.secondary)
                                .disabled(downloader.isDownloading || !isLicenseAgreed)
                            } else {
                                Button(action: {
                                    downloader.downloadModel { path in
                                        settings.modelPath = path
                                    }
                                }) {
                                    Label("download_model_btn", systemImage: "arrow.down.circle")
                                        .font(.system(.subheadline, design: .rounded).bold())
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 38)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.palestineGreen)
                                .disabled(downloader.isDownloading || !isLicenseAgreed)
                            }
                        }
                        
                        if let error = downloader.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundColor(.palestineRed)
                                .padding(8)
                                .background(Color.palestineRed.opacity(0.1))
                                .cornerRadius(6)
                        }
                        
                        Divider()
                            .padding(.vertical, 4)
                        
                        // MARK: - Automatic AI Models Section (DDColor & LaMa)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                Image(systemName: "sparkles")
                                    .font(.title2)
                                    .foregroundColor(.indigo)
                                    .frame(width: 32)
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("settings_auto_models_title")
                                        .font(.headline)
                                    
                                    let allReady = settings.isDDColorModelInstalled && settings.isLaMaModelInstalled
                                    Text(allReady ? "auto_models_all_ready" : "auto_models_auto_download_notice")
                                        .font(.subheadline.bold())
                                        .foregroundColor(allReady ? .palestineGreen : .blue)
                                }
                            }
                            
                            Text("settings_auto_models_desc")
                                .font(.system(.subheadline, design: .rounded))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            
                            // Model Status List
                            VStack(spacing: 8) {
                                HStack {
                                    Image(systemName: "paintpalette.fill")
                                        .foregroundColor(.orange)
                                    Text("settings_model_ddcolor_label")
                                        .font(.system(.subheadline, design: .rounded).bold())
                                    Spacer()
                                    Text(settings.isDDColorModelInstalled ? "status_ready" : "status_auto_on_demand")
                                        .font(.system(.caption, design: .rounded).bold())
                                        .foregroundColor(settings.isDDColorModelInstalled ? .palestineGreen : .secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill((settings.isDDColorModelInstalled ? Color.palestineGreen : Color.secondary).opacity(0.12)))
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
                                
                                HStack {
                                    Image(systemName: "photo.badge.plus")
                                        .foregroundColor(.indigo)
                                    Text("settings_model_lama_label")
                                        .font(.system(.subheadline, design: .rounded).bold())
                                    Spacer()
                                    Text(settings.isLaMaModelInstalled ? "status_ready" : "status_auto_on_demand")
                                        .font(.system(.caption, design: .rounded).bold())
                                        .foregroundColor(settings.isLaMaModelInstalled ? .palestineGreen : .secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill((settings.isLaMaModelInstalled ? Color.palestineGreen : Color.secondary).opacity(0.12)))
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
                            }
                            
                            // Reveal in Finder button for Models folder
                            let modelsDir = DDColorRunner.modelsDir
                            Button(action: {
                                if !FileManager.default.fileExists(atPath: modelsDir.path) {
                                    try? FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
                                }
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: modelsDir.path)
                            }) {
                                Label("reveal_models_folder", systemImage: "folder.badge.gearshape")
                                    .font(.system(.subheadline, design: .rounded))
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.blue)
                            .padding(.leading, 4)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.04)))
                        
                        Divider()
                            .padding(.vertical, 4)
                        
                        // MARK: - InfiniSplat Section
                        let infiniRunner = InfiniSplatRunner.shared
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                Image(systemName: "sparkles")
                                    .font(.title2)
                                    .foregroundColor(.purple)
                                    .frame(width: 32)
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("settings_infinisplat_title")
                                        .font(.headline)
                                    
                                    Text(infiniRunner.isEnvironmentReady ? "settings_infinisplat_status_ready" : "settings_infinisplat_status_not_ready")
                                        .font(.subheadline.bold())
                                        .foregroundColor(infiniRunner.isEnvironmentReady ? .palestineGreen : .orange)
                                }
                            }
                            
                            Text("settings_infinisplat_desc")
                                .font(.system(.subheadline, design: .rounded))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            
                            // InfiniSplat Model File Info
                            VStack(alignment: .leading, spacing: 10) {
                                Label("model_path", systemImage: "folder.fill")
                                    .font(.system(.subheadline, design: .rounded).bold())
                                
                                HStack(spacing: 12) {
                                    HStack {
                                        Image(systemName: "internaldrive.fill")
                                            .foregroundColor(.purple.opacity(0.8))
                                        
                                        if let ckpt = infiniRunner.checkpointURL {
                                            let sizeStr = infiniRunner.checkpointFileSizeString.map { " (\($0))" } ?? ""
                                            Text("\(ckpt.lastPathComponent)\(sizeStr)")
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                                .font(.system(.subheadline, design: .monospaced))
                                                .foregroundColor(.purple)
                                                .fontWeight(.medium)
                                        } else {
                                            Text("not_selected")
                                                .font(.system(.subheadline, design: .rounded))
                                                .foregroundColor(.secondary)
                                        }
                                        
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 38)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.05), lineWidth: 1))
                                    
                                    Button(action: { infiniRunner.selectCustomDirectory() }) {
                                        Text("select_button")
                                            .font(.system(.subheadline, design: .rounded).bold())
                                            .padding(.horizontal, 12)
                                            .frame(height: 38)
                                    }
                                    .buttonStyle(.bordered)
                                }
                                
                                if infiniRunner.checkpointURL != nil {
                                    Button(action: {
                                        infiniRunner.revealInFinder()
                                    }) {
                                        Label("reveal_in_finder", systemImage: "magnifyingglass")
                                            .font(.system(.subheadline, design: .rounded))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundColor(.blue)
                                    .padding(.leading, 4)
                                } else {
                                    if infiniRunner.isDownloadingModel {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ProgressView(value: infiniRunner.downloadProgress)
                                                .progressViewStyle(.linear)
                                                .tint(.purple)
                                            Text(infiniRunner.downloadStatusMessage)
                                                .font(.system(.caption, design: .rounded))
                                                .foregroundColor(.secondary)
                                        }
                                        .padding(.top, 4)
                                    } else {
                                        Button(action: {
                                            Task {
                                                try? await infiniRunner.downloadCheckpoint()
                                            }
                                        }) {
                                            Label("btn_infinisplat_download", systemImage: "arrow.down.circle")
                                                .font(.system(.subheadline, design: .rounded).bold())
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 36)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.purple)
                                        .padding(.top, 4)
                                    }
                                }
                            }
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.05)))
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.purple.opacity(0.03)))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.purple.opacity(0.12), lineWidth: 1))
                    }
                    .padding(20)
                    .padding(.bottom, 24)
                }
                .tabItem {
                Label("settings_model", systemImage: "sparkles.rectangle.stack")
            }
        }
        .frame(minWidth: 540, idealWidth: 550, maxWidth: 620, minHeight: 660, idealHeight: 760, maxHeight: 920)
    }
    
    private func selectModel() {
        selectOptionalModel { settings.modelPath = $0 }
    }
    
    private func selectOptionalModel(onSelect: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: "mlpackage")!,
            UTType(filenameExtension: "mlmodelc")!,
            UTType(filenameExtension: "mlmodel")!
        ]
        
        if panel.runModal() == .OK, let url = panel.url {
            onSelect(url.path)
        }
    }
}

