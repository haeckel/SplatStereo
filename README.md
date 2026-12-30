# SplatStereo 🌌

[![Version](https://img.shields.io/badge/version-2.4.1-brightgreen.svg)](https://splatstereo.p-media.jp/)
[![Status](https://img.shields.io/badge/status-Active%20Development-orange.svg)](#development-status)
[![Platform](https://img.shields.io/badge/platform-macOS%2027.0+-lightgrey.svg)](https://apple.co/macos)
[![Technology](https://img.shields.io/badge/tech-3DGS%20%7C%20SPZ%20v4%20%7C%20glTF%202.0%20%7C%20Metal%20%7C%20CoreML-blue.svg)](https://splatstereo.p-media.jp/)

**SplatStereo** is a professional macOS application for generating, visualizing, and animating **3D Gaussian Splatting (3DGS)** environments from a single static image. 

> [!WARNING]
> **Development Status & User Participation / 現在開発中のお知らせ**
> **SplatStereo** is currently under **active development** (現在開発中). Users who download and use this application are participating in **improving the app's specifications and debugging** (アプリの仕様向上およびデバッグ作業へのご協力). Unexpected bugs, instability, and specification changes may occur as development progresses.

By leveraging Apple's cutting-edge **SHARP** technology, the state-of-the-art **InfiniSplat** surface-aligned architecture, and a completely native **Apple Silicon Metal** graphics engine, it allows creators to reconstruct photorealistic 3D spaces and export cinematic video sequences with advanced stereo (3D) support.

---

## 🚀 Key Features

### 📷 MPO / Spatial HEIC / SBS Stereo Pair Auto-Import & 3DGS Stereo Detection Notice (v2.4.1)
- **MPO / 空間写真 HEIC / SBS ステレオペア自動インポート ＆ `.mpo` / `.MPO` 全面対応**: `StereoWAFTPairImporter` 統合および開くパネル・ドラッグ＆ドロップ・バッチ変換シート・`Info.plist` の拡張により、MPO・Apple 空間写真 HEIC・SBS ステレオペアをそのまま取り込めるようになりました。
- **3DGS 生成シートへのステレオペア検出通知表示**: ステレオペア（MPO / SBS / 空間写真）を検出した際、現行の 3DGS モデル（SHARP / InfiniSplat）は単眼入力仕様のため左眼画像から 3DGS ファイルを生成する旨を 3DGS 生成シートへ明示表示します。

### 🌟 SPZ v4 (CZstd), glTF 2.0 (`KHR_gaussian_splatting`), Higher-Order SH Parity & macOS 27.0+ Native Foundation (v2.4.0)
- **Pure Swift SPZ v4 コーデック ＆ 静的 `CZstd`（v1〜v3 読込互換）**: 外部動的ライブラリ非依存の静的 `CZstd`（Zstandard v1.5.7, BSD 3-Clause）を組み込み、高圧縮 3DGS フォーマット `.spz` v4 の入出力（v1〜v3 読込互換・`SPZ_ADOBE_coordinate_system` 拡張対応）を実装しました。
- **glTF 2.0 / GLB 3DGS 入出力（`KHR_gaussian_splatting` ＆ SPZ 圧縮 GLB）**: Khronos glTF 2.0 `KHR_gaussian_splatting` および SPZ 圧縮サブ拡張（`KHR_gaussian_splatting_compression_spz_2` / `KHR_gaussian_splatting_compression_spz`）準拠の `.glb` / `.gltf` 読込・書き出しと決定論的テストを実装しました。
- **3DGS モデル書き出し UI・UTType／D&D・`.ssplat` ラウンドトリップ ＆ 拡張子ベース `NSOpenPanel`**: `.ply` / `.spz` / `.glb` / `.gltf` の書き出し UI、UTType 登録、ドラッグ＆ドロップ読込、`.ssplat` プロジェクト往復、および拡張子ベースの `NSOpenPanel` フィルタリングを統合しました。
- **高次球面調和関数（SH0〜SH3）インターリーブ修正 ＆ 回帰テスト**: `FastSplatPLYReader` における高次 SH 係数インターリーブ不整合を修正し、SH0〜SH3 回帰テストを追加しました。
- **`macOS 27.0+` ネイティブ基盤統一（`Edition: 2026.12 · macOS 27 Native`）**: 全ターゲット（本体＋QuickLook 拡張）を `macOS 27.0+`（Apple Silicon）へ統一し、`update-macos27.json` チャネルへ移行しました（`macOS 14〜26` 最終互換版 `v2.3.2` はアーカイブ維持）。`SplatStereoTests` スモーク＆コーデックテスト基盤も整備しました。

### 🎯 16-bit RGB+D Parity, StereoStudioCore Sync & Localization Cleanup (v2.3.2)
- **48-bpp 16-bit RGB+D Parity & StereoStudioCore Sync**: Synced with the latest `StereoStudioCore` including 48-bpp 16-bit RGB+D reception alignment.
- **Localization Cleanup**: Disambiguated `cancel_generation_button` and deduplicated EN/JA localization keys.

### 📖 Bilingual In-App Help Switcher & Documentation Sync (v2.3.1)
- **Bilingual In-App Help & Language-Aware Online Manual (`StudioDocumentationSupport`)**: Added a Japanese/English language picker and language-aware online manual button to `StereoStudioCore`'s `HelpView`, and unified Help menu links.
- **Documentation Sync & Legacy Model Cleanup**: Updated built-in help (ja/en), `docs/manual_ja.md`, `THIRD_PARTY_NOTICES.md`, and online docs/credits, removing deprecated `Stable Diffusion 1.5 Inpainting CoreML` notices in favor of active `DDColor` and `LaMa` attributions.

### ✨ 2026.12 Shared Model Hub Milestone & 2DtoStereo Handoff (v2.3.0)
- **Unified 5-App Shared AI Model Storage (`StereoStudioCore v1.0.0`)**: Automatically searches and shares AI models stored in the cross-app folder `~/Library/Application Support/StereoStudio/Models/` alongside SplatStereo's own models folder, with `2DtoStereo` cross-app compatibility.
- **Shared Edition Label**: Displays `2026.12 · Shared Model Hub` in the About window.

### ⚡️ High-Throughput Gaussian PLY Packing & Studio Handoff (v2.2.5)
- **Gaussian PLY Packing & MetalSceneView 3DGS Pipeline**: Refined Gaussian PLY packing and MetalSceneView 3DGS rendering pipeline stability alongside updated project entitlements.
- **Studio Handoff Integration**: Added Studio Handoff URL scheme support for seamless cross-app transfer across Stereo Studio apps.

### ⚡️ SHARP 3DGS Engine Acceleration & Memory-Aligned Vertex Copy (v2.1.6)
- **Accelerated 3x3 Jacobi Decomposition Kernel**: Inlined Jacobi rotation matrices for Gaussian covariance solving, eliminating nested loop overhead and branching when extracting 3D principal axes and rotation quaternions.
- **High-Throughput Gaussian Vertex & PLY Buffer Packing**: Overhauled 14-attribute vertex construction using tuple-based contiguous memory copying (`copyMemory`), delivering substantially faster 3DGS generation and PLY serialization.

### 💾 Project File (.ssplat) Source Image Embedding & 1-Click Recovery (v2.1.5)
- **Source Image Embedding in Project Files**: Embeds source image data when saving projects created from 2D images (configurable in General Settings and Save dialog, enabled by default; avoids embedding for external PLY files to prevent file bloating).
- **One-Click 3DGS Regeneration**: Added a dedicated recovery button to regenerate missing 3DGS (.ply) directly from embedded image data while preserving all saved bookmarks and camera calibrations.

### 👀 2-Pass Independent Metal SBS Pipeline, Half SBS Aspect Fix & Pivot Depth Precision (v2.1.4)
- **True 2-Pass Independent Metal SBS Rendering & `sbsComposite` Pipeline**: Replaced single-pass SBS rendering (via Vertex Amplification + `copyComposite`) with independent 2-pass left/right rendering (`leftEyeColorTexture` / `rightEyeColorTexture` & dedicated depth textures) composited by the new `sbsComposite` compute kernel. Eliminates single-eye duplication issues observed on some Apple Silicon environments across live preview, still image save, and video export, with unified `swapEyes` handling.
- **Half SBS (HSBS) Projection & Export Aspect Synchronization**: Synchronizes `isHalfSBS` in real time to `MetalSceneRenderer` and aligns per-eye aspect ratio calculations for Half SBS squeezed projection across live rendering, custom-resolution saves, and Spatial Photo exports.
- **SBS Right-Half Pivot Depth Sampling Fix**: Updated `samplePivotAt` so clicking on the right half of an SBS view directly samples the full-resolution right-eye depth texture (`rightEyeDepthTexture`) for accurate 3D orbit pivot placement.

### ⚡ Flicker-Free Metal Video Export, 12x Faster Radix Sort & 5-Tab Studio Core (v2.1.3)
- **Flicker-Free Export Synchronization**: Enforces dedicated video export isolation (`isExportingVideo`) and generation-tracked depth sort synchronization (`prepareExportSort` / `poseGeneration`), ensuring every exported frame renders strictly from its fully sorted pose buffer with zero preview interference.
- **Close-Up Sort Stability & HDR Output Clamping**: Switched depth sorting to camera-forward projection (`sortByDistance = false`) to eliminate back-to-front flipping in close-up shots, and clamped vertex shader sRGB color outputs to `[0.0, 1.0]` to prevent additive HDR blend flashes.
- **12x Faster O(N) 3-Pass LSD Radix Sort**: Replaced $O(N \log N)$ sorting with an 11+11+10-bit 3-pass LSD Radix Sort in `SplatSorter`, accelerating 1.18M-splat sorting from ~181 ms down to ~15 ms.
- **Unified 5-Tab Studio Inspector (`⌘1`–`⌘5`) & Batch Apply**: Organized controls into five scoped tabs (*General*, *Framing*, *Motion*, *Stereo*, *Export*) matching DepthStereo and PanorStereo, complete with scope banners and single-click **Apply All KF** actions.
- **Shared `StereoStudioCore` & Cross-App Workflow**: Integrated the common Swift package for unified exporters, ergonomics, and updater UX, adding cross-app studio preset copy/paste (`⌘⌥C` / `⌘⌥V`) and automatic left-eye color extraction when importing RGB+D PNGs (`*_rgbd.png`).

### 💎 Dual 3DGS Generation Engine: SHARP vs InfiniSplat (v2.1.1)
- **Native Dual Engine Integration**: One-click switching between **⚡️ SHARP (Standard / Fast)** and **💎 InfiniSplat (High-Fidelity / Surface-Aligned)** directly within the 3DGS generation interface.
- **Engine Selection & Trade-Off Matrix (Video vs Still Stereo Photo)**:
  - 🎬 **For Video, Swing Animation & Landscapes: Choose 【⚡️ SHARP (Standard)】**: Reconstructs 3DGS scenes in ~1 second via CoreML in true metric space. Minor edge artifacts are naturally masked by dynamic camera motion perception, providing rock-solid stability for outdoor scenes, horizons, and wide depth-range environments.
  - 🖼️ **For Still Stereo Photos, Portraits & Print: Choose 【💎 InfiniSplat (High-Fidelity)】**: Leverages Apple's Depth Pro and implicit surface-area-proportional sampling in ~30-35s (Apple Silicon MPS). When inspecting static stereoscopic pictures (via 3D glasses, VR headsets, or lenticular print), viewers closely scrutinize frozen silhouettes where SHARP's pixel grid cracks cause severe visual fatigue. InfiniSplat completely eliminates silhouette tearing and cracks, restoring continuous, figurine-smooth 3D surfaces on human faces and clothing. *(Recommended to use SHARP for wide open outdoor scenes).*
- **Strict User-Initiated Download Model**:
  - InfiniSplat weights (`infinisplat_rgb.ckpt`, ~3.14 GB) are downloaded **strictly when the user clicks the Download button**. No automated background downloads or network telemetry.
- **Unified Model Management & Automatic Memory Reclamation**:
  - SplatStereo-specific neural models (SHARP, InfiniSplat) reside in `~/Library/Application Support/SplatStereo/Models/`, and since v2.3.0 shared auxiliary/depth models (LaMa, DDColor, etc.) are automatically discovered from the 5-app shared folder `~/Library/Application Support/StereoStudio/Models/` with zero redundant downloads.
  - InfiniSplat executes within an isolated, sandboxed Python subprocess with zero debugger environment pollution. Upon PLY generation, **the subprocess terminates and frees 100% of memory (10-12 GB RAM/VRAM) immediately back to macOS**.
  - In-app telemetry displays model file size (~3.14 GB), storage location, and an instant "Reveal in Finder" shortcut.

### 📐 Auto-Convergence, Ergonomic Safety & Smart Scene Loading (v2.1.0)
- **Automatic Stereo Window Alignment on Initial Load**: Detects and aligns the zero-parallax plane (convergence) to the subject's depth upon opening .ply models, preventing excessive pop-out and double-image fatigue immediately.
- **Glitch-Free Smart Scene Display**: Eradicated pre-sort visual artifacts by enforcing hardware sort synchronization (`hasCompletedFirstSort`) before unhiding viewports, ensuring immediate, pristine 3D clarity.
- **Ergonomic Stereoscopic Safety Indicator**: Real-time angular disparity (degrees) and vergence-accommodation conflict (diopters D) monitoring alongside a dynamic Percival comfort zone gauge (emerald green) and safety limiter.
- **Dynamic Floating Window (DFW)**: Intelligent proscenium masking (Off / Auto / Fixed) preventing stereoscopic window violations at frame edges.
- **Physical Cinema Rig Telemetry**: Real-world camera rig interaxial (mm) and convergence (m) telemetry calculated strictly via Bercovitz stereoscopic geometry.
- **100% Backward Compatibility**: Perfectly preserves legacy keyframe coordinate systems and Stereo Window / Stereo Base calibration ranges.

### 🧠 Intelligent Memory Optimization & Zero-Leak 3DGS Pipeline (v2.0.9)
- **Automatic Post-Generation AI Model Unloading (Memory-Priority Mode)**: Automatically unloads heavy Core ML models (SHARP, LaMa, DDColor, Gemma Vision) immediately after 3DGS synthesis and PLY export. App resident memory smoothly drops from ~4.8 GB back to the baseline ~790 MB, ensuring ultra-stable performance on memory-constrained systems.
- **Configurable Memory Preferences**: Added a toggle switch in Settings (`Command + ,`) > "AI Models" to choose between "Release AI models after generation (Memory Priority, Default ON)" and "Keep resident in memory (Speed Priority)" for repeated batch generation. Includes an instant "Release AI Models Now" manual cache clearing button.
- **Zero-Leak Splat Sorting & Memory Management**: Eliminated legacy background sorting loop leaks in `SplatSorter` and old renderer instances during model transitions.
- **Zero-Heap Allocation Vector Unprojection**: Completely eliminated over 42 million heap memory allocations (`malloc`) in Gaussian 3D unprojection by converting coordinate transforms to pure stack-allocated scalar math.
- **High-Throughput PLY Serializer**: Optimized binary PLY construction with preallocated contiguous buffer copying, eliminating over 32 million `Data.append` calls and drastically accelerating PLY file writing.

### 🌈 AI Monochrome Colorization & Pristine 3DGS Synthesis (v2.0.8)
- **Zero-Loss Neural Colorization (DDColor CoreML + Vision Hybrid)**: Colorize black-and-white and sepia photos with 100% resolution & sharpness retention (Luminance Lock: $ channel preservation) using state-of-the-art deep learning (DDColor Tiny CoreML from ICCV 2023). Accurately distinguishes people, hair, skin, metallic camera bodies, granite walls, skies, foliage, and water.
- **Capsule-Core Geometry & Fine Skintone Enhancement**: Integrated smooth capsule-core distance extrapolation to achieve 100% natural, lifelike skintone on profile ears, earlobes, and camera-holding hands without haloing onto dark hair or metallic surfaces. Completely fixed upside-down lip coordinate rendering.
- **Direct 3DGS (.ply) & Outpainting Generation**: Extrapolate wide margins (16:9, etc.) via LaMa CoreML directly on vibrant colorized imagery, synthesizing cinematic 3D Gaussian Splatting environments in one seamless step.
- **Open-Source License Compliance (Apache 2.0)**: Fully verified and documented Apache 2.0 licensing for DDColor and LaMa neural models in `THIRD_PARTY_NOTICES.md`.

### 🎨 Pristine LaMa AI Outpainting & Ergonomic Stereoscopy (v2.0.7)
- **Ultra-Pristine Resolution-Free Outpainting**: Completely eliminated tiled patchwork artifacts (e.g., hallucinated wheat fields, dark night skies, or reddish sunsets) caused by square SD 1.5 compression on vertical/slit margins. Directly adopts full-resolution LaMa CoreML extrapolation, seamlessly extending natural skies and ground with zero seams or distortion in ~3 seconds.
- **Full Stereo Control Accessibility & Ergonomic Baseline (`12.0`)**: Unlocked Stereo Window and Stereo Baseline controls in 2D single-view mode. Calibrated default stereo baseline to 12.0 (angular disparity ±0.73°), strictly following Percival's zone of comfort (within ±1.0°) for effortless, fatigue-free 3D immersion.
- **Keyframe Editing & Numeric Input Workflow**: Refined playback/export duration calculations for loop sequences, stabilized parameter preservation during keyframe navigation, and integrated instant focus dismissal on Enter/Esc to restore keyboard shortcuts.

### 👁️ Ergonomic Baseline & Natural AI Outpainting (v2.0.6)
- **Ergonomic Default Stereo Baseline (`12.0`)**: Calibrated default stereo depth from 30.0 (±1.82°) to 12.0 (±0.73° angular disparity), strictly adhering to Percival's zone of comfort (±1.0°) and cinematic safety standards (±0.5°–0.8°) for effortless, fatigue-free 3D immersion. Stereo Window and Baseline controls remain fully accessible across all view modes.
- **Instant Numeric Input Keyboard Shortcut Handoff**: Pressing Enter/Return in numeric input fields instantly commits values and dismisses text focus, allowing playback (Spacebar) and navigation shortcuts to trigger immediately.
- **Background-Only Clean AI Outpainting**: Eliminated human figure hallucination when expanding to wide aspect ratios (16:9). Permanently excludes people/crowds from prompts while integrating curated scene prompt banks.
- **Rock-Solid Sequence Playback & Inverse Black Point**: Refined loop modulo duration calculations and added exact linear inverse transformation (`restoreLinearChannel`) for pristine PLY export fidelity.

### 📐 Geometric Source Framing & Bidirectional Swing Pivot (v2.0.5)
- **Foreground-to-Background Swing Pivot (`-1.0 to +1.0`)**: Expanded Swing Pivot controls to cover `-1.0 to +1.0` (default `0.0`), shifting the rotation center up to 80% closer toward the camera on the negative side so close-up foreground subjects can be anchored right on their front surface across both Metal and WebGL.
- **Unified Swing Viewpoint & Metal Stability**: Unified vertical swing baseline (`initialPhi = 90.0°`), eliminated unintended camera shifts when adjusting Swing Pivot in Metal mode, and synchronized horizontal/vertical swing sliders with active Swing Pivot and keyframe Undo/Redo states.
- **Full Keyframe Synchronization (v2.0.4)**: Triggering "Reset to Source View" seamlessly updates and saves the camera origin `(0, 0, 0)`, gaze target, exact FOV, stereo focus (`-60`), model offsets, and fresh thumbnails directly into the active keyframe.
- **True Origin Alignment**: Positions camera at the authentic ML-Sharp origin `(0, 0, 0)` to reproduce exact 100% source photo perspective without clipping or distortion.
- **Dynamic Contain FOV**: Automatically calculates the exact field of view fitting any display aspect ratio so that heads, feet, and surroundings never get cropped.
- **Auto Stereo Window Locking**: Mathematically derives the zero-parallax plane (`focus = -60`) matching the primary subject distance immediately upon import.
- **Extended Zoom Range (100.0x)**: Inspect micro-details and fine disparity with up to 100x telephoto magnification across sliders, gestures, and inputs.
- **Smart Keyframe Selection Playback**: Selecting two or more keyframes automatically toggles the playback button into a dedicated loop preview mode (▶⃝).

### ⚡ Apple Silicon Native Metal Engine (v2.0.1)
- **Direct GPU Rasterization**: Native MetalKit pipeline delivering silky-smooth 60/120fps ProMotion stereoscopic preview without browser or WebKit overhead.
- **Ultra-Fast Binary PLY Loader (v2.0.1)**: Custom `FastSplatPLYReader` delivers 50–100x loading speedup, streaming 18M+ point models directly into GPU buffers in seconds.
- **High-Performance 30+ FPS Playback (v2.0.1)**: Adaptive GPU subsampling and sort freezing guarantee silky-smooth preview animations even with massive point clouds.
- **Unified 35.0° FOV & Zero Vignetting (v2.0.1)**: Aligned base FOV across Metal and WebGL, completely eliminating edge cutoffs and circular boundary vignetting in 1:1, square, and anaglyph views.
- **Real-Time Half-Lambert Shading**: Automatic normal estimation with adjustable light azimuth, elevation, intensity, ambient fill, and shadow contrast.
- **Metal Background Blending**: Real-time solid color and gradient background rendering via compute shaders.
- **Polarized 3D Enhancements**: Fullscreen scanline phase synchronization and Left/Right eye swapping.
- **Native Offline Exporter**: High-speed, crystal-clear offline rendering for images, animations, Spatial Photos, and Spatial Videos.

### 🧠 SHARP AI Generation & Outpainting
- **Single Image to 3D**: Generate high-fidelity 3DGS models from one photo in seconds.
- **AI Peripheral Outpainting**: Expand image boundaries in 7 distinct directions (All, Horizontal, Vertical, Top Only, Bottom Only, Left Only, Right Only) using LaMa CoreML (Fast Fourier Convolution Inpainting) to eliminate edge clipping during camera swings and wide-angle motions.
- **Reset to Source View (v2.0.4)**: Pixel-perfect geometric framing reconstruction strictly aligned with camera origin, aspect ratio, optimal stereo window, and instant keyframe synchronization.
- **Optimized for Apple Silicon**: Lightning-fast inference using CoreML and Metal.
- **Black Recovery Mode**: Advanced adjustment to prevent gaps in dark areas (shadows, clothing).

### 🕶️ Advanced Stereo Vision
- **Multiple Viewing Modes**: Side-by-Side (SBS, Half SBS), LRRL, Dubois Anaglyph, Color/Gray Anaglyph, and Interlaced.
- **Expanded Stereo Window**: Dynamic stereo convergence adjustment extended to [-300, +300] for extreme pop-out and push-back effects.
- **Interactive Controls**: Fine-tune focus distance and parallax depth in real-time.
- **Stereo Realist Homage**: A refined UI/UX inspired by the classic 1950s Stereo Realist camera.

### 🎬 Cinematic Animation & Export
- **Keyframe Editor**: Precision control over camera coordinates, rotation, zoom, and stereo settings.
- **Dynamic Shading & Lighting**: Custom lighting parameters (intensity, direction, ambient) can be saved per keyframe and interpolated smoothly during playback.
- **Advanced Easing**: Smooth camera path control with Ease In/Out, Elastic, Bounce, Step, and Bullet Time options.
- **Animation Presets**: Built-in styles like *Circular Swing*, *Handheld* (natural shake), and *Orbit*.
- **Professional Export**: High-resolution video output (up to 4K/60fps) via AVFoundation.

---

## 🛠️ Tech Stack

| Component | Technology |
| :--- | :--- |
| **Framework** | SwiftUI (App Logic & UI) |
| **Primary Rendering** | Apple Silicon Native Metal (MetalKit / Custom Shaders / MetalSplatter) |
| **Fallback Rendering**| WebGL 2.0 / Three.js (via WKWebView) |
| **AI Inference** | CoreML (Apple SHARP, DDColor Colorization, LaMa Outpainting) & InfiniSplat (PyTorch MPS) |
| **3DGS Formats** | PLY (SH0–SH3), SPZ v4 (static `CZstd`, v1–v3 read compatible), glTF 2.0 / GLB (`KHR_gaussian_splatting` & SPZ-compressed GLB), `.ssplat` |
| **Shared Core** | `StereoStudioCore v1.1.0` (Shared Model Hub, Exporters, Ergonomics, Studio Handoff) |
| **Video Engine** | AVFoundation |
| **OS Support** | macOS 27.0+ (Apple Silicon Required; legacy macOS 14–26 archive: v2.3.2) |

---

## 📦 Installation

1. **Download**: Get the latest `SplatStereo-macOS27.dmg` from the [official site](https://splatstereo.p-media.jp/) or GitHub Releases.
2. **Install**: Drag `SplatStereo.app` to your `Applications` folder.
3. **Launch**: Double-click to open. The app is fully notarized by Apple for a secure experience.
4. **AI Setup**: Go to `Settings (⌘,) > AI Model` to download the required model data (approx. 2.67GB).

---

## 📖 Documentation

- [**User Manual (日本語)**](docs/manual_ja.md): Detailed usage guide and shortcuts.
- [**Technical Specification**](docs/specification.md): Architectural details and technical roadmap.
- [**Third-Party Notices**](THIRD_PARTY_NOTICES.md): Open-source licenses (MetalSplatter MIT License, Three.js, etc.).

---

## 🤝 Contribution & License

This project is currently a private development. For inquiries or support, please visit the [Official Website](https://splatstereo.p-media.jp/).

© 2026 SplatStereo Project. All rights reserved.
Inspired by the timeless design of the Stereo Realist.
