# SplatStereo (SHARP) ソフトウェア製品仕様書 (v2.4.0)

---

## 1. 概要 (Introduction)

**SplatStereo** (内部開発コード: **SHARP**) は、3D Gaussian Splatting (3DGS) 技術、Apple Silicon Native Metal レンダリング技術、**デュアル 3DGS 生成エンジン（SHARP vs InfiniSplat）**、およびシリーズ共通 Swift パッケージ **StereoStudioCore** をコアに据えた、macOS 向けのプロフェッショナル向け 3D ビジュアライゼーションおよびステレオ（立体視）アニメーション作成アプリケーションです。

単一の静止画から深度情報および 3D 空間を高精度に再構成し、高度なカメラ制御によるキーフレームアニメーションの作成、人間工学に基づいた立体視安全性（パーシバル快適帯・DFW）の監視、多様なステレオ表示方式による立体視プレビュー、および AVFoundation / Metal を用いた高品質な動画・画像エクスポートを提供します。

Apple Silicon (Mシリーズ) に最適化されており、SwiftUI によるネイティブで洗練された UI、新世代の **MetalKit Native レンダリングエンジン**、そして用途に応じてワンクリックで選択可能な「高速標準モデル (SHARP)」と「高品位表面整列モデル (InfiniSplat)」により、クリエイターのあらゆる制作ニーズに応える先進的な 3DGS 制作環境を実現しています。

---

## 2. 機能仕様 (Functional Specifications)

### 2.0 レンダリングエンジン (Rendering Engine)
- **Apple Silicon Native Metal レンダラー (標準)**:
  - Apple Silicon GPU のユニファイドメモリアーキテクチャに最適化された MetalKit (`MTKView`) + カスタム Metal シェーダーパイプライン。
  - **超高速バイナリ PLY リーダー (`FastSplatPLYReader`)**: 新設計の独自バイナリパーサーにより、PLYモデルの読み込み速度を従来比 50〜100倍に高速化。1,800万点（1.5GB超）の超大規模モデルも数秒で直接GPUバッファへ展開・表示。
  - **高速アニメーションプレビュー (30+ FPS)**: 再生中のアダプティブ GPU サブサンプリングと CPU ソート凍結により、巨大モデルでもフレーム落ちのない滑らかなプレビュー再生を実現（一時停止時は自動的に 100% の最高品質フルソートに復帰）。
  - **基準画角 35.0度統一によるケラレ解消**: 基準画角（FOV）を 35.0度に最適化し、1:1 正方形やアナグリフ等の表示時にも周辺部の円形ケラレ（黒い欠け）を完全解消。四隅いっぱいまで美しい構図を Metal / WebGL 間で完全一致。
  - **WebGL完全準拠の操作性・アニメーション**: WebGLと同一のオービット回転、スクロールズーム方向、モデルドラッグ、スイングピボット、全9種のイージング、カメラシェイク、各種モーションプリセットをネイティブ統合。
  - **リアルタイム Half-Lambert ライティング**: スプラット法線を自動算出し、方位角（0°〜360°）、仰角（0°〜90°）、主光源強度、環境光強度、影コントラストによるリアルタイム陰影を頂点シェーダーで高速計算。
  - **背景色合成**: 単色および上下リニアグラデーション背景をコンピュートシェーダーでリアルタイムブレンド。
  - **超高速ステレオコンピュート合成**: 2D, SBS, Half SBS (HSBS), LR/RL, 偏光インターレース, 各種アナグリフ（赤青・カラー・Dubois）を Metal コンピュートシェーダーで並列処理。
  - **偏光表示 (Interlaced) の強化**: 全画面表示時の偶数・奇数走査線位相同期、および左右スワップ（Swap Eyes）に完全対応。
  - **スマートシーン起動（グリッチフリー表示）[v2.1.0]**: モデル読み込み時、正確なカメラ姿勢での本深度ソートが完了するまで未ソートバッファの描画を完全遮断（`hasCompletedFirstSort` ガード導入）。画面中央のポップアップカードを排除し、手前〜奥まで完璧に整ったクリアで美しい立体映像が瞬時にパッと立ち上がるスマート表示を実現。
  - **ゼロリーク・ハイパフォーマンスメモリ最適化 [v2.0.9]**:
    - `SplatSorter` の非同期バックグラウンドソートタスクが古いPLY破棄後もループし続ける問題を解決（明示的キャンセル＆リソース完全破棄）。
    - モデル切り替え時における `SplatRenderer` の明示的 `destroy()` およびチャンク・バッファプールの完全破棄。
    - `unprojectGaussians` / `symmetricEigenDecomposition3x3` において、ガウス点ごとに発生していた計4,200万回以上のヒープ動的配列アロケーション（malloc）をスタック上の純粋スカラー演算に刷新し、ヒープアロケーションを0回に最適化。
    - `savePLY` のバイナリ構築において、3,200万回以上の `Data.append` を事前一括確保＋メモリ直接コピーに最適化し、PLY保存処理を大幅に高速化・省メモリ化。
    - Metal描画ループ（`draw(in:)`）を `autoreleasepool` で保護し、コマンドバッファのフレーム毎滞留を防止。
  - **3-Pass LSD Radix Sort による O(N) 超高速深度ソート [v2.1.3]**:
    - `SplatSorter` に 11+11+10 bit（2048/2048/1024バケット）構成の 3-Pass LSD Radix Sort を新規実装し、従来の $O(N \log N)$ ソートから $O(N)$ へ刷新（118万点シーンでソート時間 約181ms → 約15ms、約12倍高速化）。
  - **フレーム同期・ちらつき根絶型オフライン Metal エクスポート [v2.1.3]**:
    - 静止画、動画、空間写真、空間ビデオのすべてのレンダリングを Metal ネイティブパイプラインから直接高画質出力。
    - 動画書き出し中は `isExportingVideo` ガードにより通常プレビュー描画（`drawInternal` / 再描画ハンドラ）と SwiftUI 状態更新の割り込みを完全遮断。
    - 書き出し専用パス `prepareExportSort(poseGeneration)` で毎フレームの非同期深度ソート完了（timeout 1.0s）を厳密に待機した上で `renderSnapshot(updateSortPose: false)` を実行し、フレーム間の前後飛び・ちらつきを完全解消。
    - `Constants.sortByDistance = false`（カメラ前方投影軸ソート）により近接クローズアップでのガウシアン逆転を防止し、`SplatProcessing.metal` で sRGB 出力を `[0.0h, 1.0h]` にクランプして高輝度加算ブレンドによるカラーフラッシュを抑止。
  - **完全 2-pass 分離 Metal SBS パイプライン & Half SBS アスペクト整合 [v2.1.4]**:
    - Side-by-Side 描画を従来の 1 テクスチャ同時描画（Vertex Amplification + `copyComposite`）から、他ステレオ方式と同一の独立 2-pass 描画（`leftEyeColorTexture` / `rightEyeColorTexture` ＆専用各眼デプステクスチャ）＋ 専用 `sbsComposite` Compute カーネル合成へ統合。一部 Apple Silicon 環境における片目コピー表示不具合を根絶し、ライブプレビュー・静止画・動画書き出し全経路で完全な左右分離と統一された `swapEyes` 制御（DFW 左右枠連動を含む）を実現。
    - `isHalfSBS` を `MetalSceneRenderer` へリアルタイム同期し、Half SBS 時の水平 1/2 スクイーズ前提の単眼アスペクト比描画・カスタム解像度保存・Spatial Photo 出力を整合。
    - `samplePivotAt` において SBS 右半面クリック時は右眼専用デプステクスチャ（`rightEyeDepthTexture`）を直接参照するよう改善。
- **設定統合**:
  - メニュー「設定... (⌘,)」の一般タブ内に「Metal レンダラーを使用 (高画質ネイティブ)」チェックボックスを配置し、標準で Metal を有効化（従来の WebGL レンダラーへのフォールバックも維持）。

### 2.1 3DGS 生成・管理
- **次世代 3DGS デュアル生成エンジン（SHARP vs InfiniSplat）[v2.1.1]**:
  - 生成シート最上部で「高速標準 (SHARP)」と「高品位表面整列 (InfiniSplat)」をワンクリックで切り替え可能。
  - 🎬 **⚡️ SHARP（標準 / 高速）**:
    - **処理時間**: 約1秒（CoreML ネイティブ推論）。
    - **空間幾何**: カメラ視点からの実寸距離を直接予測するメトリック空間出力。
    - **最適シーン**: **動画・スイングアニメーション・屋外風景・広大シーン**。
    - **特性**: カメラが動く動画やスイングモーションでは微細な粗が動体視力で自然に馴染み、遠景・地平線・空があるシーンでも幾何学的破綻を起こさず極めて安定した3D空間を瞬時に構築。
  - 🖼️ **💎 InfiniSplat（高品位 / 表面整列）**:
    - **処理時間**: 約30〜35秒（Apple Silicon MPS / 独立Pythonプロセス推論）。
    - **空間幾何**: 表面積比例サンプリング＋陰関数ニューラルフィールド（MLP）による連続表面整列。
    - **最適シーン**: **静止画ステレオ写真・室内ポートレート・フィギュア・印刷（レンチキュラー）**。
    - **特性**: 静止画ステレオ視（3Dメガネ、VRゴーグル、印刷）では被写体の輪郭をじっくり見つめるため、SHARP特有の「格子状ひび割れやトゲ」が両眼不一致の疲れを生む。InfiniSplat は人物の顔・髪・肩・衣服の境界を陶器のように滑らかな連続面として復元し、圧倒的な実在感と深みを提供。（※手前と遠景の距離差が極端に大きい屋外風景ではSHARPを推奨）。
  - **厳格なオンデマンド手動ダウンロード**:
    - InfiniSplat 重みファイル（`infinisplat_rgb.ckpt`、約 3.14 GB）は大容量のため、「手動（ダウンロードボタン押下）」時のみ取得。アプリが勝手に大容量のバックグラウンド通信を行うことは一切ありません。
  - **モデル保存先の一元化と 100% メモリ自動返却**:
    - 全モデル（SHARP, LaMa, DDColor, InfiniSplat）を共通ディレクトリ（`~/Library/Application Support/SplatStereo/Models/`）で一元管理。
    - InfiniSplat は独立した Python サブプロセスとして隔離実行されるため、推論完了と同時にプロセスが終了し、使用した全メモリ（RAM/VRAM 約10〜12GB）が OS へ即座に 100% 自動返却。アプリ本体の常駐メモリを一切圧迫しない設計。
  - **3DGS生成後のAIモデル自動解放（メモリ優先モード）[v2.0.9]**:
    - 3DGS生成（SHARPモデル推論およびPLY保存）完了直後に、SHARP本体および周辺拡張（LaMa、DDColor、Gemma Vision）のAIモデルをメモリ（Core ML / VRAM）から即座にアンロードし、常駐メモリを約4.8GBから初期起動時の約790MB前後へ自動復帰。
    - 「設定」ウィンドウ（⌘,）の「AI モデル」タブに、「3DGS生成後にAIモデルを解放（メモリ優先 / デフォルト有効）」のトグルスイッチを追加し、連続生成の高速化を優先したい場合は「モデル常駐（速度優先）」へ切り替え可能。即座に手動解放できる「常駐中のAIモデルを今すぐ解放」ボタンも新設。
- **AIモノクロ写真超高品位カラー化（DDColor + Visionハイブリッド）[v2.0.8]**:
  - 白黒・セピア写真をピントやディテール100%無劣化（Luminance Lock: $L$ チャンネル完全保持）のまま、ICCV 2023 のディープラーニングモデル「DDColor Tiny（Core ML）」によるシーン意味理解（人物、黒髪、肌、金属カメラ、石壁、空、森、海等）に基づいて自然光フィルムのように高品位に着色。
  - カプセル型コア領域アルゴリズムにより横顔の耳・もみあげ・耳たぶまで自然な血色で完全一体化。
- **AI周辺拡張（Outpainting / スイング端切れ防止）[v1.7.0 / v2.0.7 最適化]**:
  - 広角カメラワークや大きなスイングモーションを行った際に、3DGS空間の外縁（黒い端切れ・描画欠落）が視界に入るのを防止するため、元画像の外周を事前に自動拡張して 3DGS を生成するパイプラインを搭載。
  - **LaMa CoreML (Fast Fourier Convolution Inpainting)**: 解像度フリーの直接外挿を採用し、元画像の解像度やアスペクト比を完璧に維持したまま周囲空間を境界線なくシームレスに拡張（モデルサイズ約200MB、初回利用時に全自動ダウンロード・事前準備不要）。従来の正方形圧縮によるタイリングやパッチワーク（麦畑・夕焼け等の不要な幻覚）を完全根絶。
  - **左右分割プレビューUI & 2ステップワークフロー**: AI生成シート内に拡張前後の2Dプレビュー、元枠ガイド（Frame Guide）表示、拡張後2D画像の単体書き出し（PNG/JPEG）、および拡張画像からの直接3DGS生成フローを提供。
  - **拡張方向およびマージン指定**: 全体、横のみ、縦のみに加え、単一方向（上のみ・下のみ・左のみ・右のみ）の拡張、および +10%〜+30% のマージン比率指定に対応。
- **生成の非同期キャンセル**:
  - 推論プロセス中に「生成中止」をクリックすると、`withTaskCancellationHandler` を介してバックグラウンドの推論プロセスを即座にリソースリークなく安全に中断・終了。
- **バッチ変換 (Batch Conversion)**:
  - 複数画像の一括 3DGS 生成処理を自動で行う専用の「バッチ変換シート」を搭載。周辺拡張設定や同名ファイルの上書き/スキップ判定に対応。

### 2.2 リアルタイム 3DGS ビューワー
- **カメラナビゲーション**:
  - Orbit Controls に基づく直感的なカメラ操作（ドラッグによる回転、ホイール/ピンチによるズーム、右クリックドラッグによる平行移動）。
  - **スイング支点（ピボット）設定**: スイング動作の物理的な回転中心をスライダーで細かく微調整可能。調整範囲は `-1.0〜+1.0`（デフォルト `0.0`）。近接3Dモデルの最前面付近にも支点を設定可能。
  - **スイング角度のリアルタイム算出とキーフレーム同期**: カメラの絶対座標から水平スイング角度（H）および垂直スイング角度（V）をリアルタイムに計算し、インスペクターに絶対値として表示。
  - **ズーム (FOV) 調整**: 0.5〜100.0（超望遠）の微細ズームに対応。
  - **元画像ビューに戻す（元画像ビュー幾何学完全復元 / Reset to Source View）**:
    - ML-Sharp 生成モデルの真のカメラ原点 (0, 0, 0) を基準に、画面の縦横比に応じて元画像全体が 1 ピクセルもはみ出さずに画面内に美しく収まる画角（FOV）を厳密に自動算出。
    - ステレオ視差幾何学に基づき、被写体にピタリとステレオウィンドウが合う最適値（focus = -60）を自動設定。タイムライン選択中キーフレームへの上書き保存にも完全連動。
  - **スマートキーフレーム選択再生**:
    - タイムライン上でキーフレームを複数選択している場合、再生ボタンが自動的に「選択再生（▶⃝）」へと切り替わり、選択範囲のみを瞬時にループプレビュー。

### 2.3 人間工学ステレオ（Ergonomic Stereoscopy）＆ 自動調整 [v2.1.0 強化]
立体視における生理的快適性と視覚疲労防止を徹底追究した人間工学システムを統合。
- **初期読み込み時の「自動ステレオウィンドウ調整」＆スマート表示**:
  - .plyモデル読み込み時、中央被写体の奥行き深度を解析してステレオウィンドウを自動合致。飛び出し過多による二重像を防止し、奥に美しく広がる自然な3D構図を即座に復元。
- **人間工学セーフティ・インジケーター**:
  - リアルタイム視差角（°）および調節・輻輳不一致（ジオプター D）の計測。
  - パーシバル快適帯（Percival's Zone of Comfort: エメラルドグリーン）の動的インジケーターおよび安全リミッターを搭載。
- **ダイナミック・フローティング・ウィンドウ (DFW: Dynamic Floating Window)**:
  - 画面左右のフレーム境界における視差破壊（窓違反・ウィンドウバイオレーション）を防止する動的プロセニアム・マスク機能（オフ/自動/固定）。
- **物理シネマ・リグ情報（実寸テレメトリー）**:
  - バーコビッツ公式（Bercovitz Equation）に基づく実寸ベースライン（mm）や収束距離（m）等の物理リグ光学テレメトリー表示。
- **過去プロジェクト・キーフレームとの100%完全後方互換性**:
  - ステレオウィンドウ（-300〜300）およびステレオベース（0〜200）の幾何学的マッピングを完全復元・完全互換化。

### 2.4 画質調整機能（明るさ・コントラスト・ブラックポイント）
3DGSモデルの表示全体に対して、「明るさ（Brightness）」および「コントラスト（Contrast）」の微調整、および「ブラックポイント」の -1.0〜+1.0 の広範囲調整を可能にするスライダーと数値入力を提供。
- ピクセル補正処理（Metal / WebGL 共通）:
  - 明るさ補正: $\text{rgba.rgb} = \text{clamp}(\text{rgba.rgb} + \text{brightness}, 0.0, 1.0)$
  - コントラスト補正: $\text{factor} = 1.0 + \text{contrast}$, $\text{rgba.rgb} = \text{clamp}((\text{rgba.rgb} - 0.5) \times \text{factor} + 0.5, 0.0, 1.0)$
  - ブラックポイント補正:
    - $\text{BP} > 0.0$: $\text{clamp}((\text{rgba.rgb} - \text{BP}) / (1.0 - \text{BP}), 0.0, 1.0)$
    - $\text{BP} < 0.0$: $\text{clamp}(\text{rgba.rgb} \times (1.0 - |\text{BP}|) + |\text{BP}|, 0.0, 1.0)$

### 2.5 ステレオ（立体視）表示モード
多様な立体視環境および 2D 表示のプレビューと出力をサポート。
1. **2D**: 標準的な 2D 表示。
2. **Side-by-Side (SBS)**: 左右のビューを横並びに配置する標準立体視方式。
3. **Half SBS (HSBS)**: アスペクト比を1/2に水平圧縮して格納する方式。
4. **LRRL (左右反転 SBS)**: 交差法用などの立体視方式。
5. **Dubois Anaglyph**: Dubois アルゴリズムに基づく高品質赤青アナグリフ。
6. **Color Anaglyph**: カラー情報を保持した赤青アナグリフ。
7. **Gray Anaglyph**: グレースケールに変換した赤青アナグリフ。
8. **Interlaced**: 偏光3Dモニター等に対応する走査線交互立体視（左右スワップ対応）。
- **カスタマイズ**: 境界線の色と太さ（0〜10px）、アスペクト比トリミング（Native, 16:9, 4:3, 1:1, 5:6, 9:16, カスタム）、単色/グラデーション背景色、左右スワップ。

### 2.6 キーフレーム・タイムラインアニメーション
- **編集セクションの論理分割**:
  - **キーフレーム：カメラ＆立体感**（パープル）: 座標、ターゲット、FOV、ロール、ステレオウィンドウ、奥行き、補間、FPS設定など。
  - **キーフレーム：モーション**（モーションピンク）: 手ブレ（Camera Shake）、循環スイング（Circular Swing）、軸移動（Move Axis）、リピートなど。
- **多彩な補間（イージング）方式（全9種）**:
  - *デフォルト*, *スムーズ*, *直線*, *イーズイン*, *イーズアウト*, *エラスティック*, *バウンス*, *ステップ*, *バレットタイム*
- **タイムライン同期と操作安全性**:
  - 複数選択時の安全ロック、現在選択中キーフレームの強調表示（太さ 3.5、グロー効果半径 10px）。

### 2.7 エクスポート (書き出し) 機能
- **動画書き出し (Video Export)**:
  - AVFoundation を用いた高品質 H.264/HEVC 動画ファイル（.mp4/.mov）書き出し。
  - 解像度（720p, 1080p, 2160p(4K), カスタム数値入力: 256〜3840px）、FPS（24, 30, 60fps 等）。
- **静止画書き出し (Snapshot)**:
  - 高解像度静止画の瞬時エクスポート（累積カウンターシグナルによる連続書き出し安定化）。
- **ポートレート写真 (深度付きHEIC) エクスポート**:
  - 3DGS 空間から立体視深度マップを抽出し、Apple写真アプリでボケ調整が可能な「深度付きHEIC写真」を出力。
- **空間写真 (Spatial Photo) / 空間ビデオ (Spatial Video) エクスポート**:
  - Vision Pro 等に対応した空間写真・空間ビデオ出力。
- **パラメータ自動付加サフィックス**:
  - 設定されたステレオモードや空間写真設定に応じて、デフォルトファイル名にサフィックス（`_sbs`, `_hsbs`, `_lrrl`, `_spatial`, `_portrait`, `_x`, `_seq` 等）を自動付加。

### 2.8 非同期通知Undoシステム
- `NotificationCenter` を経由した非同期イベント通知モデルによる完全な状態同期。
- 高速連打時のフィードバック上書きガード（ミュートガード ＆ クールダウン時間制御）。
- 数値入力フィールドでの `Cmd + Z` / `Cmd + Shift + Z` の確実なハンドリング。
- 単キーショートカット（Space: 再生/停止, F: フルスクリーン, T: タイムライン開閉, S: 立体視切替, X: 左右スワップ）。

---

## 3. ユーザーインターフェース (UI/UX) 設計

### 3.1 5タブ構成 Studio インスペクター＆シリーズ連携 (⌘1〜⌘5) [v2.1.3]
StereoStudio 三部作（SplatStereo / DepthStereo / PanorStereo）で完全統一された5タブ構成を採用し、各タブ最上部にスコープバナー（全体共通 / 選択中キーフレーム対象）を表示。単一選択キーフレーム時には **「全KF適用」** ボタンによる一括パラメータ同期が可能。
1. **基本設定 (General)**: アスペクト比・カスタム比率、背景（単色/グラデーション）、プレビュー解像度（ショートカット: `⌘1`）。
2. **構図・色調 (Framing & Color)**: カメラ座標、ズーム（FOV）、ロール、モデル位置（X/Y/Z）、ライティング、明るさ・コントラスト・黒レベル復元（ショートカット: `⌘2`）。
3. **動画演出 (Motion)**: 手ブレ、軌道スイング、軸移動、補間イージング、フレームドロップ設定（ショートカット: `⌘3`）。
4. **立体視・深度 (Stereo & Depth)**: 立体視方式、左右スワップ、自動ステレオウィンドウ調整、Focus・Depth、人間工学セーフティ・DFW・物理シネマリグ表示（ショートカット: `⌘4`）。
5. **書き出し・出力 (Export)**: 動画・静止画・空間写真・空間ビデオ・ポートレート HEIC 書き出し、ループ/遷移制御（ショートカット: `⌘5`）。
- **シリーズ横断プリセットクリップボード (`⌘⌥C` / `⌘⌥V`) ＆ RGB+D PNG 取り込み**: StereoStudio 三部作間で立体視・表示設定をクリップボード共有可能。また `*_rgbd.png` ドロップ時には左眼カラー画像を自動抽出して 3DGS 生成に取り込みます。

### 3.2 UI 操作性の最適化
- **UI大文字モード**: UI全体の文字サイズを約1.2倍に拡大するアクセシビリティ対応。
- **パラメータ個別リセットボタン**: 全スライダー・入力フィールドにワンクリック初期化ボタンを完備。
- **サンドボックス環境下でのドラッグ＆ドロップ物理隔離**:
  - SwiftUI 最新の `Transferable` プロトコル（`.dropDestination`）を採用。
  - モーダルシート表示中はビュー階層の物理的登録解除（`unregisterDraggedTypes()`）と非表示化により、macOS 27.0+ 環境でのドラッグ競合クラッシュを排除。加えて `.ply`（SH0–SH3 整合）/ `.spz` v4（静的 `CZstd`・v1–v3 互換）/ `.glb`・`.gltf`（`KHR_gaussian_splatting` & SPZ 圧縮 GLB）の完全入出力を実装。

---

## 4. ソフトウェアアーキテクチャとデータフロー

### 4.1 全体コンポーネント構成

```mermaid
graph TD
    UI[SwiftUI App / ContentView] <-->|状態管理 / レンダラー切替| MTR[MetalSceneView / MTKView]
    UI <-->|フォールバック / 双方向通信| WKV[WKWebView / WebGL Renderer]
    UI -->|3DGS生成要求| SMR[SHARPModelRunner (CoreML)]
    UI -->|3DGS生成要求| ISR[InfiniSplatRunner (独立Pythonプロセス)]
    UI -->|モノクロ着色要求| DDR[DDColorRunner (CoreML)]
    UI -->|周辺拡張要求| OPR[OutpaintRunner (LaMa CoreML)]
    SMR -->|生成された .ply| MTR
    ISR -->|生成された .ply| MTR
    UI -->|エクスポート要求| EXP[VideoExporter / AVFoundation]
    MTR -->|Metal テクスチャ / CVPixelBuffer| EXP
```

- **共通基盤パッケージ (`StereoStudioCore`)**:
  - `StudioAboutView`, `StudioHelpView`, `StudioUpdateManager`, `StudioPresetClipboard`, `StudioErgonomics`, `StudioVideoExporter`, `StudioSpatialPhotoExporter`, `StudioPortraitPhotoExporter` をシリーズ共通パッケージとして提供。
- **SwiftUI App (`SHARPApp`, `ContentView`, `AppSettings`)**:
  - アプリのライフサイクル、5タブ Studio インスペクター UI、状態監視、ショートカット、オートセーブ、モデル管理。
- **MetalKit Native レンダラー (`MetalSceneView`, `MetalSceneRenderer`, `SplatRenderer`, `SplatSorter`)**:
  - MetalKit (`MTKView`) とカスタムシェーダー（`SplatProcessing.metal`）による Apple Silicon 最適化描画、3-Pass LSD Radix Sort、書き出し専用フレーム同期。
- **デュアル 3DGS 生成エンジン**:
  - **SHARPModelRunner**: Apple CoreML ネイティブ推論による高速標準 3DGS 生成（約1秒）。
  - **InfiniSplatRunner**: ZJU3DV による表面整列 3DGS 生成（約30〜35秒、MPS、独立Pythonサブプロセス実行・推論後100%メモリ自動返却）。
- **AI補助モデルランナー**:
  - **DDColorRunner**: 白黒写真の無劣化 AI 超高品位カラー化。
  - **OutpaintRunner**: LaMa CoreML による解像度フリー AI 周辺拡張。
- **互換エイリアス・ブリッジ (`UpdateManager.swift`)**:
  - `StereoStudioCore` のアップデート機構・各エクスポーター・人間工学モジュールへの統合。

---

## 5. データ構造・ファイルフォーマット仕様

### 5.1 プロジェクトファイル (`.ssplat`) フォーマット
SplatStereo プロジェクトは、人間が読める JSON 形式で保存されます。

#### JSON 構造定義例 (`ProjectData`):
```json
{
  "plyPath": "/Users/user/Documents/model.ply",
  "exportPreset": "bookmark",
  "exportDuration": 5.0,
  "exportRepeats": 1,
  "isSmoothTransition": true,
  "isPlayContinuously": true,
  "isLoopSequence": true,
  "exportFrameDrop": 60,
  "useFrameDrop": false,
  "settings": {
    "stereoMode": 0,
    "focus": 0.0,
    "depth": 12.0,
    "roll": 0.0,
    "bgMode": 0,
    "backgroundColor": "#000000FF",
    "backgroundColorBottom": "#333333FF",
    "displayMode": 0,
    "stereoBorderSize": 2.0,
    "stereoBorderColor": "#000000FF",
    "fov": 35.0,
    "isSwapped": false,
    "modelOffset": 0.0,
    "modelOffsetX": 0.0,
    "modelOffsetY": 0.0,
    "swingPivot": 0.0,
    "lightingEnabled": true,
    "lightAzimuth": 45.0,
    "lightElevation": 50.0,
    "lightIntensity": 2.10,
    "ambientIntensity": 2.20,
    "shadowContrast": 2.0,
    "restoreBlackPointEnabled": false,
    "restoreBlackPoint": 0.0,
    "brightness": 0.0,
    "contrast": 0.0,
    "dfwMode": 1
  },
  "bookmarks": [
    {
      "id": "A4FB23CE-981D-49EC-88F4-EEBDCE4C9C12",
      "thumbnail": "iVBORw0KGgoAAAANSUhEUgAA...",
      "position": [0.0, 0.0, 5.0],
      "target": [0.0, 0.0, 0.0],
      "up": [0.0, 1.0, 0.0],
      "fov": 35.0,
      "roll": 0.0,
      "focus": -60.0,
      "depth": 12.0,
      "duration": 5.0,
      "waitTime": 0.0,
      "interpolation": "smooth",
      "fps": 10,
      "useFrameDrop": false,
      "useCameraShake": false,
      "shakeSpeed": 5,
      "shakeAmount": 0.5,
      "videoPreset": "bookmark",
      "orbitAngle": 20.0,
      "orbitDirection": 1,
      "moveAxis": "horizontal",
      "moveAmount": 1.5,
      "repeats": 1.0,
      "modelOffset": 0.0,
      "modelOffsetX": 0.0,
      "modelOffsetY": 0.0,
      "swingPivot": 0.0,
      "isLocked": false,
      "lightingEnabled": true,
      "lightAzimuth": 45.0,
      "lightElevation": 50.0,
      "lightIntensity": 2.10,
      "ambientIntensity": 2.20,
      "shadowContrast": 2.0,
      "restoreBlackPoint": 0.0,
      "brightness": 0.0,
      "contrast": 0.0
    }
  ]
}
```

### 5.2 サムネイル付きファイルアイコンと Quick Look (`SplatStereoThumbnail`)
- **カスタムファイルアイコン**: 保存時、最初のキーフレームのレンダリングサムネイルをファイルアイコンとして自動埋め込み（右下に「SS」赤バッジ）。
- **Quick Look Extension**: Finder 上でスペースキーを押すだけで専用プレビューを表示。スレッド安全な `CGImageSource` / `CGContext` 描画によりフリーズ・デッドロックを完全防止。

---

## 6. ディレクトリ・主要ファイル構成

```
/SplatStereo
│
├── README.md                        # プロジェクト概要・導入ガイド
├── Readme.text                      # リリース履歴・リリースノート
├── THIRD_PARTY_NOTICES.md           # オープンソースライセンス通知
├── build_dmg.sh                     # ../scripts/build_release_dmg.sh 呼び出しラッパー
├── background.png                   # ビルド用背景画像
│
├── /docs                            # 開発ドキュメントおよび技術調査レポート
│   ├── specification.md             # 本製品仕様書 (v2.1.6)
│   ├── manual_ja.md                 # アプリケーション操作マニュアル（日本語）
│   └── ...                          # 各種調査技術レポート等
│
├── /scripts                         # 開発用およびアセットメンテナンス用スクリプト
│
├── /website                         # 公式Webサイトおよびアップデート配信
│   ├── index.html                   # 公式トップページ
│   ├── docs.html / docs_en.html     # オンラインマニュアル（日本語・英語）
│   ├── credits.html                 # 謝辞およびオープンソースクレジット
│   ├── trilogy-shared.css / .js     # 三部作共通ナビ・コンポーネント
│   ├── update.json                  # アプリアップデートメタデータ
│   └── script.js / styles.css       # スクリプトおよびスタイル
│
└── /SHARP                           # アプリケーションソースコードのメインディレクトリ
    ├── SHARPApp.swift               # アプリの起動、メニューコマンド、設定管理、Studio連携
    ├── ContentView.swift            # メインUI、5タブインスペクター、状態監視、オートセーブ
    ├── AppSettings.swift            # グローバル設定、レンダラー設定、UI大文字モード、モデル管理設定
    │
    ├── /MetalRender                 # Apple Silicon Native Metal 3DGS レンダリングエンジン
    │   ├── /MetalSplatter           # MetalKit ラスタライザー、SplatSorter (Radix Sort)、シェーダー
    │   ├── /PLYIO                   # PLY/Splat バイナリ非同期ストリーミングパーサー (FastSplatPLYReader)
    │   └── /Scene                   # MetalSceneRenderer、MetalSceneView、書き出しフレーム同期
    │
    ├── SHARPModelRunner.swift       # Apple CoreML ネイティブ推論エンジン（SHARP、約1秒）
    ├── InfiniSplatRunner.swift      # 次世代 3DGS 生成エンジン（InfiniSplat、独立プロセス、推論後メモリ解放）
    ├── DDColorRunner.swift          # 白黒写真 AI 超高品位カラー化エンジン (DDColor Tiny CoreML)
    ├── OutpaintRunner.swift         # 解像度フリー AI 周辺拡張エンジン (LaMa CoreML)
    ├── ModelDownloader.swift        # AIモデルの手動オンデマンドダウンロード・進捗管理
    ├── WebViewPreview.swift         # WebGL (WKWebView) レンダリングブリッジ (フォールバック)
    ├── UpdateManager.swift          # StereoStudioCore StudioUpdateManager エイリアス
    ├── BatchConversionSheet.swift   # 複数画像の一括 3DGS 自動生成バッチ処理UI
    ├── Info.plist                   # アプリバンドルメタデータ
    │
    ├── help_ja.html                 # アプリ内ヘルプ（日本語、FAQアコーディオン内蔵）
    ├── help_en.html                 # アプリ内ヘルプ（英語）
    └── portrait_template.heic       # ポートレート写真書き出し用メタデータ内蔵HEICテンプレート
```
*(※ AboutView・HelpView・VideoExporter・SpatialPhotoExporter・PortraitPhotoExporter・StereoErgonomics は共通 Swift Package `../StereoStudioCore` へ統合されています。)*

---

## 7. ヘルプ・Q&A仕様

アプリ内ヘルプ画面 (`help_ja.html`, `help_en.html`) には、アコーディオン形式の FAQ セクションが実装されており、以下のトラブルシューティングを網羅しています。

- **デュアル 3DGS 生成エンジンの使い分けガイド**: 動画・スイングアニメーション向き（SHARP） vs 静止画ステレオ写真・ポートレート・印刷向き（InfiniSplat）の比較基準。
- **AI モデルのダウンロードと配置**: 手動ダウンロードボタンによるオンデマンド取得、一元化共通ディレクトリ（`~/Library/Application Support/SplatStereo/Models/`）の仕様、「Finderで表示」操作。
- **推論後のメモリ自動返却とメモリ優先モード**: 独立プロセス終了による 100% メモリ返却、および CoreML モデルの即時アンロード機能。
- **自動ステレオウィンドウ調整と人間工学セーフティ**: パーシバル快適帯インジケーター（エメラルドグリーン）と DFW による窓違反防止。
- **バッチ処理時のリソース管理**: 複数ファイル生成時の進行管理と安全なキャンセルの仕組み。
- **暗部復元モードの調整**: 暗い画像から 3DGS を生成する際のブラックポイント設定。
- **Finder 上での PLY ファイルプレビュー制限**: システムの負荷を防ぐため、カラム表示やアイコン表示ではなく「リスト表示」を推奨するガイダンス。

---

## 8. 今後の課題・ロードマップ

1. **複数モデルの同時配置・合成 (Multi-Splat Scene)**:
   - シーン内に複数の 3DGS モデル（.ply）を同時に読み込み、個別に位置・回転・スケールを制御してひとつのシーンとして再構築・合成する機能の検討。
2. **ポリゴンメッシュ（OBJ / USDZ）エクスポート**:
   - 3DGS のガウシアン点群データから、一般的な 3D ソフト（Blender や Unity）や AR 表示で活用できるポリゴンメッシュ（.obj, .usdz 形式）に変換・書き出しを行う機能の設計・検討。
3. **ステレオ 3DGS 直接編集・スカルプト**:
   - 不要な背景ガウシアンや浮遊ノイズ（フロート）をブラシで直接消去・トリミングできる 3D ボックス/ラッソツールの導入検討。

---
© 2026 SplatStereo Project. All rights reserved.
