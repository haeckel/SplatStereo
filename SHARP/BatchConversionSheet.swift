import SwiftUI
import UniformTypeIdentifiers
import StereoStudioCore

struct BatchConversionSheet: View {
    @Environment(\.dismiss) var dismiss
    @StateObject private var batchProcessor = BatchProcessor()
    @ObservedObject var runner: SHARPModelRunner
    @StateObject private var settings = AppSettings.shared
    
    
    @State private var showConflictAlert = false
    @State private var showStopConfirm = false
    @State private var modelLoadingError: String? = nil
    
    var body: some View {
        VStack(spacing: 0) {
            headerView
            
            Divider()
            
            if batchProcessor.state == .processing || batchProcessor.state == .completed || batchProcessor.state == .cancelled {
                processingView
            } else {
                ScrollView {
                    settingsContentView
                }
                
                Divider()
                
                footerView
            }
        }
        .frame(width: 580)
        .frame(minHeight: 560, idealHeight: 640, maxHeight: 720)
        .background(Color(NSColor.windowBackgroundColor))
        .alert("batch_collision_title", isPresented: $showConflictAlert) {
            Button("batch_overwrite", role: .destructive) {
                batchProcessor.startProcessing(runner: runner, collisionOption: .overwrite)
            }
            Button("batch_skip") {
                batchProcessor.startProcessing(runner: runner, collisionOption: .skip)
            }
            Button("batch_cancel_btn", role: .cancel) { }
        } message: {
            Text("batch_collision_message")
        }
        .confirmationDialog("batch_stop_confirm_title", isPresented: $showStopConfirm) {
            Button("batch_stop_confirm_ok", role: .destructive) {
                batchProcessor.stop()
            }
            Button("batch_stop_confirm_cancel", role: .cancel) { }
        } message: {
            Text("batch_stop_confirm_message")
        }
    }
    
    // MARK: - Subviews
    
    private var headerView: some View {
        HStack {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up.fill")
                    .foregroundStyle(LinearGradient(colors: [.blue, Color(red: 0.4, green: 0.8, blue: 1.0)], startPoint: .top, endPoint: .bottom))
                    .appSemanticFont(.title2)
                
                Text("batch_conversion_title")
                    .appSemanticFont(.headline, weight: .bold)
            }
            
            Spacer()
            
            if batchProcessor.state != .processing {
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .appSystemFont(size: 13, weight: .bold)
                        .foregroundColor(.secondary)
                        .padding(7)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
    
    private var settingsContentView: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Description Card
            HStack(spacing: 14) {
                Image(systemName: "info.circle.fill")
                    .foregroundColor(Color(red: 0.5, green: 0.75, blue: 1.0))
                    .appSemanticFont(.title3)
                
                Text("batch_description")
                    .appSystemFont(size: 13)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(Color.blue.opacity(0.06))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.blue.opacity(0.12), lineWidth: 1)
            )
            
            VStack(alignment: .leading, spacing: 18) { // Refined spacing
                // Input Section
                VStack(alignment: .leading, spacing: 10) {
                    Label("input_files_label", systemImage: "folder.badge.plus")
                        .appSemanticFont(.subheadline, weight: .bold)
                        .foregroundColor(.primary)
                    
                    HStack(spacing: 12) {
                        HStack {
                            if batchProcessor.inputURLs.isEmpty {
                                Text("not_selected")
                                    .foregroundColor(.secondary.opacity(0.6))
                            } else {
                                Text("files_count \(batchProcessor.totalFiles)")
                                    .fontWeight(.semibold)
                                    .foregroundColor(.blue)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.1), lineWidth: 1))
                        
                        Button(action: { selectInputs() }) {
                            Text("select_inputs_btn")
                                .appSemanticFont(.body, weight: .bold)
                                .padding(.horizontal, 16)
                                .frame(height: 40)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                
                // Output Section
                VStack(alignment: .leading, spacing: 10) {
                    Label("output_folder_label", systemImage: "folder.fill.badge.plus")
                        .appSemanticFont(.subheadline, weight: .bold)
                        .foregroundColor(.primary)
                    
                    HStack(spacing: 12) {
                        HStack {
                            if let out = batchProcessor.outputDirectory {
                                Text(out.path)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.blue)
                            } else {
                                Text("not_selected")
                                    .foregroundColor(.secondary.opacity(0.6))
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.1), lineWidth: 1))
                        
                        Button(action: { selectOutput() }) {
                            Text("select_output_btn")
                                .appSemanticFont(.body, weight: .bold)
                                .padding(.horizontal, 16)
                                .frame(height: 40)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("high_precision_mode", systemImage: "sparkles")
                        .appSemanticFont(.subheadline, weight: .bold)
                        .foregroundColor(.primary)
                    
                    Spacer()
                    
                    Text(settings.blackPoint == 0 ? "OFF" : String(format: "%.2f", settings.blackPoint))
                        .appSystemFont(size: 11, weight: .bold, design: .monospaced)
                        .foregroundColor(.blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.blue.opacity(0.1)))
                }
                
                Slider(value: $settings.blackPoint, in: -0.03...0.0, step: 0.01)
                    .tint(.blue)
                
                Text("high_precision_desc")
                    .appSystemFont(size: 12)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("outpaint_mode_label", systemImage: "arrow.up.left.and.arrow.down.right")
                        .appSemanticFont(.subheadline, weight: .bold)
                        .foregroundColor(.primary)
                    
                    Spacer()
                    
                    let badgeText: String = {
                        guard settings.outpaintMode != 0 else { return "OFF" }
                        switch settings.outpaintAspectTarget {
                        case 1: return "16:9"
                        case 2: return "4:3"
                        case 3: return "1:1"
                        case 4: return "5:6"
                        case 6: return "9:16"
                        case 5: return String(format: "%.0f:%.0f", settings.outpaintCustomWidth, settings.outpaintCustomHeight)
                        default:
                            let pct = String(format: "+%.0f%%", settings.outpaintMargin * 100)
                            switch settings.outpaintDirection {
                            case 1: return "\(String(localized: "outpaint_dir_h_short")) \(pct)"
                            case 2: return "\(String(localized: "outpaint_dir_v_short")) \(pct)"
                            case 3: return "\(String(localized: "outpaint_dir_top_short")) \(pct)"
                            case 4: return "\(String(localized: "outpaint_dir_bottom_short")) \(pct)"
                            case 5: return "\(String(localized: "outpaint_dir_left_short")) \(pct)"
                            case 6: return "\(String(localized: "outpaint_dir_right_short")) \(pct)"
                            default: return pct
                            }
                        }
                    }()
                    
                    Text(badgeText)
                        .appSystemFont(size: 11, weight: .bold, design: .monospaced)
                        .foregroundColor(settings.outpaintMode == 0 ? .secondary : .blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(settings.outpaintMode == 0 ? Color.secondary.opacity(0.1) : Color.blue.opacity(0.1)))
                }
                
                Picker("", selection: Binding<Int>(
                    get: { settings.outpaintMode == 0 ? 0 : 1 },
                    set: { settings.outpaintMode = $0 }
                )) {
                    Text("outpaint_mode_off").tag(0)
                    Text("outpaint_mode_sd").tag(1)
                }
                .pickerStyle(.segmented)
                
                if settings.outpaintMode != 0 {
                    // アスペクト比選択グリッド
                    VStack(alignment: .leading, spacing: 6) {
                        Text("aspect_ratio")
                            .appSystemFont(size: 12, weight: .bold)
                            .foregroundColor(.secondary)
                        
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                            InspectorGridButton(
                                titleKey: "outpaint_aspect_original",
                                iconName: nil,
                                ratio: 0,
                                isSelected: settings.outpaintAspectTarget == 0,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 0
                            }
                            InspectorGridButton(
                                titleKey: "aspect_16_9",
                                iconName: nil,
                                ratio: 16.0/9.0,
                                isSelected: settings.outpaintAspectTarget == 1,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 1
                            }
                            InspectorGridButton(
                                titleKey: "aspect_4_3",
                                iconName: nil,
                                ratio: 4.0/3.0,
                                isSelected: settings.outpaintAspectTarget == 2,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 2
                            }
                            InspectorGridButton(
                                titleKey: "aspect_1_1",
                                iconName: nil,
                                ratio: 1.0,
                                isSelected: settings.outpaintAspectTarget == 3,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 3
                            }
                            InspectorGridButton(
                                titleKey: "aspect_5_6",
                                iconName: nil,
                                ratio: 5.0/6.0,
                                isSelected: settings.outpaintAspectTarget == 4,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 4
                            }
                            InspectorGridButton(
                                titleKey: "aspect_9_16",
                                iconName: nil,
                                ratio: 9.0/16.0,
                                isSelected: settings.outpaintAspectTarget == 6,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 6
                            }
                            InspectorGridButton(
                                titleKey: "aspect_custom",
                                iconName: nil,
                                ratio: -1,
                                isSelected: settings.outpaintAspectTarget == 5,
                                colorTheme: LinearGradient(colors: [Color.darkBlue, Color.brightBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                shadowColor: Color.brightBlue,
                                strokeColor: Color.brightBlue
                            ) {
                                settings.outpaintAspectTarget = 5
                            }
                        }
                        
                        if settings.outpaintAspectTarget == 5 {
                            HStack(spacing: 8) {
                                Text("W:")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.secondary)
                                TextField("", value: $settings.outpaintCustomWidth, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 50)
                                    .font(.system(size: 11))
                                
                                Text("H:")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.secondary)
                                TextField("", value: $settings.outpaintCustomHeight, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 50)
                                    .font(.system(size: 11))
                                
                                Spacer()
                            }
                            .padding(.top, 2)
                        }
                    }
                    
                    // 元画像比率のときのみ拡張方向の選択（全体・横のみ・縦のみ・上下左右）とマージンスライダーを表示
                    if settings.outpaintAspectTarget == 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("outpaint_direction_label")
                                .appSystemFont(size: 12, weight: .bold)
                                .foregroundColor(.secondary)
                            
                            VStack(spacing: 4) {
                                HStack(spacing: 4) {
                                    DirectionButton(titleKey: "outpaint_direction_both", isSelected: settings.outpaintDirection == 0) {
                                        settings.outpaintDirection = 0
                                    }
                                    DirectionButton(titleKey: "outpaint_direction_horizontal", isSelected: settings.outpaintDirection == 1) {
                                        settings.outpaintDirection = 1
                                    }
                                    DirectionButton(titleKey: "outpaint_direction_vertical", isSelected: settings.outpaintDirection == 2) {
                                        settings.outpaintDirection = 2
                                    }
                                }
                                HStack(spacing: 4) {
                                    DirectionButton(titleKey: "outpaint_direction_top", isSelected: settings.outpaintDirection == 3) {
                                        settings.outpaintDirection = 3
                                    }
                                    DirectionButton(titleKey: "outpaint_direction_bottom", isSelected: settings.outpaintDirection == 4) {
                                        settings.outpaintDirection = 4
                                    }
                                    DirectionButton(titleKey: "outpaint_direction_left", isSelected: settings.outpaintDirection == 5) {
                                        settings.outpaintDirection = 5
                                    }
                                    DirectionButton(titleKey: "outpaint_direction_right", isSelected: settings.outpaintDirection == 6) {
                                        settings.outpaintDirection = 6
                                    }
                                }
                            }
                        }
                        
                        HStack(spacing: 12) {
                            Text("outpaint_margin_label")
                                .appSystemFont(size: 12, weight: .bold)
                                .foregroundColor(.secondary)
                            Slider(
                                value: $settings.outpaintMargin,
                                in: 0.10...0.30,
                                step: 0.05
                            )
                            .tint(.blue)
                            
                            Text(String(format: "+%.0f%%", settings.outpaintMargin * 100))
                                .appSystemFont(size: 11, weight: .bold, design: .monospaced)
                                .foregroundColor(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        }
                    }
                    
                    // モノクロ写真のカラー化トグル
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("outpaint_colorize_toggle", isOn: $settings.outpaintColorizeMonochrome)
                            .toggleStyle(.checkbox)
                            .appSystemFont(size: 11, weight: .bold)
                            .foregroundColor(.primary)
                        
                        if settings.outpaintColorizeMonochrome {
                            Text("outpaint_colorize_desc")
                                .appSystemFont(size: 10)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 2)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .onAppear {
            settings.outpaintMode = 0
            if !runner.isModelLoaded && settings.isAIModelInstalled {
                loadModel()
            }
        }
    }
    
    private var footerView: some View {
        VStack(spacing: 0) {
            Button(action: {
                if !runner.isModelLoaded {
                    loadModel()
                    return
                }
                
                if batchProcessor.checkConflicts() {
                    showConflictAlert = true
                } else {
                    batchProcessor.startProcessing(runner: runner, collisionOption: .overwrite)
                }
            }) {
                ZStack {
                    if batchProcessor.totalFiles > 0 && batchProcessor.outputDirectory != nil {
                        LinearGradient(
                            colors: [Color.blue, Color(red: 0.3, green: 0.6, blue: 1.0)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    } else {
                        Color.secondary.opacity(0.2)
                    }
                    
                    Text("batch_start_btn")
                        .appSemanticFont(.headline, weight: .bold)
                        .foregroundColor(
                            (batchProcessor.totalFiles == 0 || batchProcessor.outputDirectory == nil) 
                            ? .secondary 
                            : .white
                        )
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .cornerRadius(10)
                .shadow(
                    color: (batchProcessor.totalFiles == 0 || batchProcessor.outputDirectory == nil) 
                    ? .clear 
                    : Color.blue.opacity(0.3), 
                    radius: 6, 
                    x: 0, 
                    y: 3
                )
            }
            .buttonStyle(.plain)
            .disabled(batchProcessor.totalFiles == 0 || batchProcessor.outputDirectory == nil)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
    
    private func loadModel() {
        let path = settings.modelPath
        guard !path.isEmpty else { return }
        Task {
            do {
                try await runner.loadModel(at: URL(fileURLWithPath: path))
            } catch {
                await MainActor.run {
                    self.modelLoadingError = error.localizedDescription
                }
            }
        }
    }
    
    private var processingView: some View {
        VStack(spacing: 30) {
            Spacer()
            
            VStack(spacing: 12) {
                Text(batchProcessor.statusMessage)
                    .appSemanticFont(.headline)
                
                ProgressView(value: batchProcessor.progress)
                    .progressViewStyle(.linear)
                    .frame(width: 300)
                
                Text(String(format: "%.1f%%", batchProcessor.progress * 100))
                    .appSemanticFont(.caption)
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            if batchProcessor.state == .processing {
                Button(action: {
                    showStopConfirm = true
                }) {
                    Label("batch_stop_btn", systemImage: "stop.fill")
                        .padding(.horizontal, 20)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            } else {
                Button("OK") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .frame(width: 100)
            }
            
            Spacer()
        }
        .padding()
    }
    
    // MARK: - Helper Methods
    
    private func selectInputs() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        var imageTypes: [UTType] = [.image]
        if let mpo = UTType(filenameExtension: "mpo") ?? UTType("public.mpo-image") {
            imageTypes.append(mpo)
        }
        panel.allowedContentTypes = imageTypes
        
        if panel.runModal() == .OK {
            batchProcessor.inputURLs = panel.urls
            Task {
                await batchProcessor.scanFiles()
            }
        }
    }
    
    private func selectOutput() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        
        if panel.runModal() == .OK {
            batchProcessor.outputDirectory = panel.url
        }
    }
}
