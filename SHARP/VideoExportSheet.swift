import SwiftUI
import StereoStudioCore

struct VideoExportSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var exporter: VideoExporter
    
    // Binding to WebView signals
    @Binding var exportFrameSignal: Int
    @Binding var exportProgress: Double
    @Binding var exportPreset: String
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("video_exporting_title")
                    .font(.headline)
                Spacer()
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            
            Divider()
            
            VStack(spacing: 20) {
                ProgressView("video_rendering_msg", value: exporter.progress, total: 1.0)
                    .progressViewStyle(.linear)
                
                HStack {
                    Text("\(Int(exporter.progress * 100))%")
                        .font(.subheadline.bold())
                    Spacer()
                    Text("video_frame_captured")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            .padding(40)
            
            Divider()
            
            Button("video_cancel_export") {
                exporter.cancelExport()
                dismiss()
            }
            .padding()
        }
        .frame(width: 350, height: 250)
        .onAppear {
            print("[VideoExportSheet] 🎬 Appeared. isExporting=\(exporter.isExporting), progress=\(exportProgress), frameSignal=\(exportFrameSignal)")
            // Safeguard: If first frame notification was lost during sheet presentation, re-kick after 0.5s
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if exporter.isExporting && exportProgress == 0.0 {
                    print("[VideoExportSheet] ⚠️ Re-triggering first frame signal (current: \(exportFrameSignal))")
                    exportFrameSignal += 1
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FrameCaptured"))) { notification in
            if let image = notification.object as? NSImage {
                handleFrameCaptured(image: image)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SpatialFrameCaptured"))) { notification in
            if let images = notification.object as? [NSImage], images.count == 2 {
                handleSpatialFrameCaptured(left: images[0], right: images[1])
            }
        }
    }
    
    // This is called when a frame is captured by WebViewPreview or MetalSceneView
    func handleFrameCaptured(image: NSImage) {
        if exporter.isExporting {
            exporter.appendFrame(image: image)
            if exporter.isExporting { // If not finished
                triggerNextFrame()
            }
        }
    }
    
    func handleSpatialFrameCaptured(left: NSImage, right: NSImage) {
        if exporter.isExporting {
            exporter.appendSpatialFrame(leftImage: left, rightImage: right)
            if exporter.isExporting { // If not finished
                triggerNextFrame()
            }
        }
    }
    
    private func triggerNextFrame() {
        // exportPreset is already set in Sidebar
        DispatchQueue.main.async {
            self.exportProgress = self.exporter.progress
            self.exportFrameSignal += 1
        }
    }
}

struct SectionView<Content: View>: View {
    let title: String
    let content: Content
    
    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundColor(.secondary)
            content
        }
    }
}
