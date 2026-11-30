# Third-Party Licenses & Attributions

PolaClip is licensed under the **MIT License** (see [LICENSE](./LICENSE)).
The project also builds on or interoperates with the following open-source projects and public-domain assets:

---

## 1. Upstream Code Attribution & Name/Icon Notice

- **Tendedero** by Alejandro Buján — **MIT License**
- **Clipline** by CtriXin — **MIT License**
  - PolaClip is derived from Clipline, which is itself derived from Tendedero by Alejandro Buján. The clipboard, screenshot, CrossSync, and pairing mechanics were ported from Clipline under the MIT License.
  - **Name and icon**: The MIT License covers the source code only. It does not grant any rights to the Tendedero name or the Tendedero icon. PolaClip uses its own name and its own icon (`assets/brand/`), and does not suggest that it is Tendedero or is endorsed by its author.

---

## 2. Third-Party Libraries & Models

| Component | Platform | License | Purpose |
| :--- | :--- | :--- | :--- |
| **ZXing Core** (`com.google.zxing:core:3.5.3`) | Android | Apache License 2.0 | Offline QR pairing code decoding (zero Google Play Services) |
| **ONNX Runtime Android** (`com.microsoft.onnxruntime:onnxruntime-android:1.20.0`) | Android | MIT License | On-device neural inference runtime for offline OCR |
| **RapidOCR / PaddleOCR PP-OCRv4 Mobile** (`ch_PP-OCRv4_det_infer.onnx`, `ch_PP-OCRv4_rec_infer.onnx`, `ppocr_keys_v1.txt`) | Android (optional on-demand download; not bundled in APK) | Apache License 2.0 | Offline Chinese/English OCR model pack (`android/licenses/OCR-Apache-2.0.txt`, `android/licenses/OCR-NOTICE.txt`) |

---

## 3. Audio Assets (CC0 1.0 Public Domain)

The following authentic mechanical camera shutter recordings bundled in `assets/sounds/` are dedicated to the public domain under **CC0 1.0 Universal (No Rights Reserved)**:

- `assets/sounds/leica_m10_shutter.wav` — Leica M10 mechanical shutter field recording (Freesound `#813225`, CC0 1.0)
- `assets/sounds/hasselblad_c500_shutter.wav` — Hasselblad 500C medium-format mechanical shutter field recording (Freesound `#520683`, CC0 1.0)

---

## 4. Platform System Frameworks

- **macOS / iOS**: Apple Vision (`VNRecognizeTextRequest`), NaturalLanguage (`NLTokenizer`), CryptoKit, Security, AVFoundation, PhotosUI (Apple SDK system frameworks).
- **Windows**: `.NET Framework 4.8`, WPF, `Windows.Media.Ocr` (Microsoft Windows system components).
- **Relay (`relay/`)**: Go standard library (BSD-3-Clause).
