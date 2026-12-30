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

---

## 6. Zstandard (zstd)

SPZ v4 compressed Gaussian splat I/O statically incorporates **[Zstandard (zstd v1.5.7)](https://github.com/facebook/zstd)** (`Packages/CZstd/`), dual-licensed under BSD-3-Clause and GPLv2; SplatStereo uses it under the **BSD 3-Clause License**:

```text
BSD License

For Zstandard software

Copyright (c) Meta Platforms, Inc. and affiliates. All rights reserved.

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

 * Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

 * Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

 * Neither the name Facebook, nor Meta, nor the names of its contributors may
   be used to endorse or promote products derived from the sponsorship or
   endorsement of products derived from this software without specific prior
   written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

---

## 7. SPZ (Niantic 3D Gaussian Splatting Compressed Format)

SplatStereo's Pure Swift SPZ v4 encoder/decoder (`SHARP/MetalRender/SplatIO/SPZ*.swift`, with v1–v3 read compatibility and `SPZ_ADOBE_coordinate_system` extension support) implements the open **[SPZ file format specification](https://github.com/nianticlabs/spz)** by Niantic Labs, originally published under the **MIT License**:

```text
MIT License

Copyright (c) 2024 Niantic, Inc.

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

## 8. Khronos glTF 2.0 & Gaussian Splatting Extensions

SplatStereo's glTF 2.0 / GLB 3D Gaussian Splatting I/O (`SHARP/MetalRender/SplatIO/GLTFGaussianSplat*.swift`) conforms to the **[Khronos glTF 2.0 Specification](https://github.com/KhronosGroup/glTF)** and its Gaussian Splatting extensions:
- **`KHR_gaussian_splatting`**: Khronos Group ratified / specification-track 3D Gaussian Splatting primitive extension (ASWF CIF color space identifiers `srgb_rec709_display` / `lin_rec709_display`).
- **`KHR_gaussian_splatting_compression_spz_2` / `KHR_gaussian_splatting_compression_spz`**: Khronos glTF SPZ-compressed Gaussian Splatting sub-extensions.
- **Trademark Notice**: glTF and the glTF logo are trademarks of The Khronos Group Inc. SplatStereo is an independent application not affiliated with or endorsed by The Khronos Group Inc.


