# Third-Party Notices & Licenses

SplatStereo incorporates open-source software and components. This document provides notice of the third-party components and their respective open-source licenses used in this application.

---

## 1. MetalSplatter

The Apple Silicon native Gaussian Splatting rasterizer, PLY/Splat file parsers, and GPU pipeline components (`SHARP/MetalRender/MetalSplatter/`, `SHARP/MetalRender/PLYIO/`, `SHARP/MetalRender/Scene/`) are based on or derived from **[MetalSplatter](https://github.com/scier/MetalSplatter)**, used under the MIT License:

```text
MIT License

Copyright (c) 2026 Sean Cier

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 2. Three.js

Three.js is used for the legacy WebGL 2.0 rendering fallback and math utilities, licensed under the MIT License:

```text
The MIT License

Copyright © 2010-2026 three.js authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

---

## 3. DDColor (CoreML)

The monochrome photo colorization engine incorporates models and algorithms derived from **[DDColor: Towards Photo-Realistic Image Colorization via Dual Decoders](https://github.com/piddnad/DDColor)** (Kang et al., ICCV 2023), with Core ML conversion by Daisuke Majima, licensed under the Apache License, Version 2.0:
- Source: [piddnad/DDColor](https://github.com/piddnad/DDColor)
- Core ML Package: [mlboydaisuke/DDColor-Tiny-CoreML](https://huggingface.co/mlboydaisuke/DDColor-Tiny-CoreML)
- License: Apache License, Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0)

---

## 4. LaMa Inpainting (CoreML)

The resolution-free high-precision extrapolation and peripheral outpainting engine incorporates models derived from **[LaMa: Large Mask Inpainting](https://github.com/advimman/lama)** (Suvorov et al., WACV 2022), with Core ML conversion by Daisuke Majima, licensed under the Apache License, Version 2.0:
- Source: [advimman/lama](https://github.com/advimman/lama) (Copyright (c) 2021 Samsung Research)
- Core ML Package: [mlboydaisuke/LaMa-CoreML](https://huggingface.co/mlboydaisuke/LaMa-CoreML)
- License: Apache License, Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0)

---

## 5. InfiniSplat

The high-fidelity surface-aligned 3D Gaussian Splatting synthesis engine incorporates models and algorithms from **[InfiniSplat](https://github.com/zju3dv/InfiniSplat)** (SIGGRAPH Asia 2026), developed by the ZJU3DV Group at Zhejiang University:
- Source: [zju3dv/InfiniSplat](https://github.com/zju3dv/InfiniSplat)
- Copyright: Copyright (c) 2026 ZJU3DV Group at Zhejiang University
- License: Project Registration License (PRL) v1.0 (Permitted free of charge for academic research, education, evaluation, and personal non-commercial use)

