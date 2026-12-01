import AppKit
import Metal
import QuartzCore
import SwiftUI

/// Real-time 120fps GPU Metal 2D FBM (Fractal Brownian Motion) burning-paper engine.
///
/// Combines multi-octave domain-warped 2D fractal noise with organic multi-point
/// ignition holes so real sticky-note pixels (text, images, dark/light chrome) visibly
/// scorch sepia-brown -> char soot-black -> ignite along a crackling incandescent
/// blackbody ember rim -> burn completely transparent to the desktop beneath, with
/// subtle rising wispy smoke and glowing embers drifting off the fire perimeter.
final class MetalPaperBurnEngine: @unchecked Sendable {
    static let shared = MetalPaperBurnEngine()

    struct Uniforms {
        var progress: Float
        var time: Float
        var aspect: Float
        var seed: Float
        var cornerRadiusNorm: Float
        var pad0: Float = 0
        var pad1: Float = 0
        var pad2: Float = 0
    }

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let pipelineState: MTLRenderPipelineState?
    let samplerState: MTLSamplerState?

    /// Total GPU burn animation duration in seconds.
    static let duration: TimeInterval = 1.05

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            self.device = nil
            self.commandQueue = nil
            self.pipelineState = nil
            self.samplerState = nil
            return
        }
        self.device = dev
        self.commandQueue = queue

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        self.samplerState = dev.makeSamplerState(descriptor: samplerDesc)

        do {
            let lib = try dev.makeLibrary(source: Self.shaderSource, options: nil)
            guard let vfn = lib.makeFunction(name: "paper_burn_vertex"),
                  let ffn = lib.makeFunction(name: "paper_burn_fragment") else {
                self.pipelineState = nil
                return
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vfn
            desc.fragmentFunction = ffn
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = true
            // Shader outputs premultiplied alpha so transparent holes & smoke blend cleanly.
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            self.pipelineState = try dev.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("PolaClip MetalPaperBurnEngine compile error: \(error)")
            self.pipelineState = nil
        }
    }

    var isAvailable: Bool { device != nil && commandQueue != nil && pipelineState != nil }

    /// Fast pixel-alpha validation guaranteeing a snapshot actually contains visible card
    /// pixels before handing off to the Metal burn overlay (prevents invisible vanish bugs).
    static func hasVisiblePixels(_ cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 8, h >= 8 else { return false }
        let sampleW = 24
        let sampleH = 24
        let bpr = sampleW * 4
        var buf = Data(count: bpr * sampleH)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let ok: Bool = buf.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base, width: sampleW, height: sampleH,
                    bitsPerComponent: 8, bytesPerRow: bpr,
                    space: cs, bitmapInfo: info
                  ) else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            return true
        }
        guard ok else { return false }
        var visible = 0
        buf.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 3, to: sampleW * sampleH * 4, by: 4) {
                if p[i] > 32 { visible += 1 }
            }
        }
        return visible >= 16
    }

    /// Uploads a CGImage (e.g. a Retina snapshot of a live sticky note) into an MTLTexture.
    func makeTexture(from cgImage: CGImage) -> MTLTexture? {
        guard let dev = device else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var raw = Data(count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let drawn: Bool = raw.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = dev.makeTexture(descriptor: desc) else { return nil }
        raw.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
            }
        }
        return tex
    }

    /// Renders a single burn frame offscreen to a CGImage (used by visual verification & unit tests).
    func renderOffscreen(source: CGImage, progress: Float, time: Float, seed: Float = 1.37) -> CGImage? {
        guard let dev = device,
              let queue = commandQueue,
              let pipeline = pipelineState,
              let sampler = samplerState,
              let srcTex = makeTexture(from: source) else { return nil }

        let w = source.width
        let h = source.height
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead]
        outDesc.storageMode = .shared
        guard let outTex = dev.makeTexture(descriptor: outDesc),
              let cmd = queue.makeCommandBuffer() else { return nil }

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = outTex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store

        var u = Uniforms(
            progress: progress,
            time: time,
            aspect: Float(w) / max(1, Float(h)),
            seed: seed,
            cornerRadiusNorm: 0
        )

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: rp) else { return nil }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(srcTex, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        cmd.commit()
        cmd.waitUntilCompleted()

        let bytesPerRow = w * 4
        var outBytes = Data(count: bytesPerRow * h)
        outBytes.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outTex.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: outBytes as CFData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: - Embedded Metal Shading Language (MSL) 2D FBM Paper Burn Shader

    static let shaderSource: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct BurnUniforms {
        float progress;
        float time;
        float aspect;
        float seed;
        float cornerRadiusNorm;
        float pad0;
        float pad1;
        float pad2;
    };

    // Full-screen triangle (3 vertices, zero vertex buffers needed)
    vertex VertexOut paper_burn_vertex(uint vid [[vertex_id]]) {
        float2 pos[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        // Flip Y for top-left CGImage/AppKit texture orientation
        out.uv = float2(pos[vid].x * 0.5 + 0.5, 0.5 - pos[vid].y * 0.5);
        return out;
    }

    // Smooth gradient/value 2D hash
    static inline float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static inline float2 hash22(float2 p) {
        float n = sin(dot(p, float2(41.0, 289.0)));
        return fract(float2(262144.0, 32768.0) * n);
    }

    static inline float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash21(i + float2(0.0, 0.0));
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    // 6-octave rotated Fractal Brownian Motion (eliminates axis-aligned grid artifacts)
    static inline float fbm6(float2 p) {
        float v = 0.0;
        float amp = 0.52;
        const float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);
        for (int i = 0; i < 6; ++i) {
            v += amp * valueNoise(p);
            p = rot * p * 2.04 + float2(17.1, 31.7);
            amp *= 0.50;
        }
        return v;
    }

    static inline float fbm4(float2 p) {
        float v = 0.0;
        float amp = 0.52;
        const float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);
        for (int i = 0; i < 4; ++i) {
            v += amp * valueNoise(p);
            p = rot * p * 2.05 + float2(11.3, 23.9);
            amp *= 0.50;
        }
        return v;
    }

    // Computes organic 2D paper burn potential in [0.0, 1.0].
    // Procedurally derives 5 distinct ignition topologies from `seed` so every burn
    // feels organic and unpredictable (center blast, 3-hole scatter, random corner
    // diagonal sweep, edges-inward frame burn, and vertical flame sheet).
    static inline float burnPotential(float2 uv, float aspect, float seed) {
        float2 p = float2(uv.x * aspect, uv.y);
        float2 seedOff = float2(seed * 3.71, seed * 2.13);

        // Domain warping gives crisp fibrous organic tear contours instead of round blobs.
        float2 warp = float2(
            fbm4(p * 2.6 + seedOff),
            fbm4(p * 2.6 + seedOff + float2(5.2, 1.3))
        );
        float macroNoise = fbm6(p * 2.9 + warp * 0.72 + seedOff);
        float microFiber = fbm4(p * 11.5 + warp * 1.4 - seedOff);

        float diag = max(0.75, length(float2(aspect, 1.0)));
        int style = int(floor(fract(seed * 0.6180339) * 5.0));
        float shape = 0.5;

        if (style == 0) {
            // 0. Center-Out Radial Blast (punches a glowing hole right from the middle outward)
            float2 c = float2((0.36 + 0.28 * fract(seed * 1.93)) * aspect, 0.34 + 0.32 * fract(seed * 2.71));
            shape = clamp(length(p - c) / (diag * 0.60), 0.0, 1.0);
        } else if (style == 1) {
            // 1. 3-Point Random Scatter (independent organic holes merging across the card)
            float2 c1 = float2((0.18 + 0.64 * fract(seed * 1.37)) * aspect, 0.18 + 0.64 * fract(seed * 2.19));
            float2 c2 = float2((0.18 + 0.64 * fract(seed * 3.11)) * aspect, 0.18 + 0.64 * fract(seed * 4.07));
            float2 c3 = float2((0.18 + 0.64 * fract(seed * 5.23)) * aspect, 0.18 + 0.64 * fract(seed * 6.41));
            float d1 = length(p - c1) / (diag * 0.58);
            float d2 = length(p - c2) / (diag * 0.62) + 0.08;
            float d3 = length(p - c3) / (diag * 0.64) + 0.16;
            float k = 0.22;
            float h12 = clamp(0.5 + 0.5 * (d2 - d1) / k, 0.0, 1.0);
            float r = mix(d2, d1, h12) - k * h12 * (1.0 - h12);
            float h123 = clamp(0.5 + 0.5 * (d3 - r) / k, 0.0, 1.0);
            shape = clamp(mix(d3, r, h123) - k * h123 * (1.0 - h123), 0.0, 1.0);
        } else if (style == 2) {
            // 2. Random Corner Diagonal Sweep (one of TL/TR/BL/BR ignites and sweeps diagonally)
            int corner = int(floor(fract(seed * 3.73) * 4.0));
            float cx = (corner == 1 || corner == 3) ? 1.0 : 0.0;
            float cy = (corner >= 2) ? 1.0 : 0.0;
            float2 c = float2(cx * aspect, cy);
            shape = clamp(length(p - c) / (diag * 0.96), 0.0, 1.0);
        } else if (style == 3) {
            // 3. Edges-Inward Frame Burn (all 4 paper edges catch fire toward a smoldering center)
            float edgeDist = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
            shape = clamp(edgeDist * 2.1, 0.0, 1.0);
        } else {
            // 4. Organic Vertical Flame Sheet (climbs bottom-up or sweeps top-down)
            bool bottomUp = fract(seed * 4.19) < 0.72;
            shape = bottomUp ? (1.0 - uv.y) : uv.y;
        }

        // Normalize combined topology + domain-warped 2D FBM cleanly onto [0.0, 1.0]
        float raw = shape * 0.56 + macroNoise * 0.44 + (microFiber - 0.5) * 0.10;
        return clamp((raw - 0.14) / 0.68, 0.0, 1.0);
    }

    // Physically inspired incandescent blackbody fire ramp
    static inline float3 blackbodyFire(float heat) {
        heat = clamp(heat, 0.0, 1.0);
        float3 darkCrimson = float3(0.42, 0.025, 0.004);
        float3 magmaOrange = float3(0.98, 0.26, 0.018);
        float3 brightAmber = float3(1.00, 0.66, 0.10);
        float3 whiteHot    = float3(1.00, 0.96, 0.76);

        float3 c = mix(darkCrimson, magmaOrange, smoothstep(0.0, 0.42, heat));
        c = mix(c, brightAmber, smoothstep(0.38, 0.78, heat));
        c = mix(c, whiteHot, smoothstep(0.76, 1.0, heat));
        return c;
    }

    fragment float4 paper_burn_fragment(
        VertexOut in [[stage_in]],
        texture2d<float> cardTex [[texture(0)]],
        sampler cardSampler [[sampler(0)]],
        constant BurnUniforms& u [[buffer(0)]]
    ) {
        float2 uv = in.uv;
        float pRaw = clamp(u.progress, 0.0, 1.0);
        // Slightly eased ignition curve: holes open quickly, linger smoothly through mid-burn, finish crisp
        float p = mix(pRaw, pRaw * pRaw * (3.0 - 2.0 * pRaw), 0.30);

        // Threshold sweeps smoothly across normalized [0.0, 1.0] potential with clean start/end margins
        float threshold = mix(-0.06, 1.08, p);

        // Evaluate 2D burn field + finite-difference gradient for subtle heat-curl UV distortion
        float field = burnPotential(uv, u.aspect, u.seed);
        float d = field - threshold;

        float eps = 0.0025;
        float gx = burnPotential(uv + float2(eps, 0.0), u.aspect, u.seed) - field;
        float gy = burnPotential(uv + float2(0.0, eps), u.aspect, u.seed) - field;
        float2 grad = float2(gx, gy);

        // Subtle heat shimmer / paper curl right along the burning perimeter
        float curlZone = smoothstep(0.10, 0.0, abs(d)) * smoothstep(0.0, 0.08, pRaw);
        float2 sampleUV = clamp(uv + grad * (0.075 * curlZone), float2(0.001), float2(0.999));

        float4 texSample = cardTex.sample(cardSampler, sampleUV);
        float baseAlpha = texSample.a;
        float3 baseRGB = baseAlpha > 0.001 ? clamp(texSample.rgb / baseAlpha, 0.0, 1.0) : float3(0.0);

        // Fade fire intensity cleanly at very start (t=0) and very end (t->1)
        float burnActive = smoothstep(0.0, 0.05, pRaw) * smoothstep(1.0, 0.90, pRaw);

        // High-frequency animated fire turbulence scrolling upward
        float2 fireCoord = float2(uv.x * u.aspect, uv.y) * 16.0;
        float fireTurb = fbm4(fireCoord + float2(sin(u.time * 2.2) * 0.35, u.time * 4.6));
        float sparkle  = valueNoise(fireCoord * 2.8 + float2(u.time * 2.1, u.time * 7.2));
        // Spatial ember modulation: some edge segments blaze orange-gold while neighbors smolder dark crimson
        float emberPulse = smoothstep(0.20, 0.85, fbm4(float2(uv.x * u.aspect, uv.y) * 9.0 + float2(u.seed * 4.1, u.time * 2.6)));

        // 1. PAPER SURVIVAL MASK (razor-crisp ragged fibrous hole cut)
        float paperMask = smoothstep(-0.0025, 0.004, d) * baseAlpha;

        // 2. REALISTIC MULTI-ZONE SCORCH & SOOT HALO soaking into real card pixels
        // Outer toasted sepia parchment (#7D410A) -> inner smoky soot (#120D0A) -> crisp black char crust
        float scorchSepia = smoothstep(0.24, 0.035, d) * burnActive;
        float scorchSoot  = smoothstep(0.13, 0.020, d) * burnActive;
        float charCrust   = smoothstep(0.042, 0.007, d) * burnActive;

        float3 sepiaTint  = float3(0.50, 0.25, 0.05);
        float3 sootColor  = float3(0.065, 0.048, 0.040);
        float3 crustColor = float3(0.028, 0.020, 0.018);

        float3 scorchedRGB = mix(baseRGB, baseRGB * sepiaTint * 1.08, scorchSepia * (0.62 + 0.25 * fireTurb));
        scorchedRGB = mix(scorchedRGB, sootColor, clamp(scorchSoot * (0.76 + 0.20 * fireTurb), 0.0, 0.92));
        scorchedRGB = mix(scorchedRGB, crustColor, clamp(charCrust * 0.97, 0.0, 0.99));

        // 3. RAZOR-THIN CRACKLING INCANDESCENT EMBER WIRE (photorealistic paper rim, NOT thick neon!)
        float rimCenter = 0.003 + (fireTurb - 0.5) * 0.004;
        float rimDist   = abs(d - rimCenter);
        float rimWidth  = 0.0042 + 0.0036 * fireTurb * (0.4 + 0.6 * emberPulse);
        float emberCore = exp(-pow(rimDist / max(0.0018, rimWidth), 2.0)) * (0.35 + 0.85 * emberPulse) * burnActive * baseAlpha;

        // Subtle glowing ember veins inside the charred carbon crust just behind the cut edge
        float crackZone = smoothstep(0.045, 0.010, d) * smoothstep(0.003, 0.012, d) * burnActive * baseAlpha;
        float cracks = pow(clamp(sparkle * fireTurb * 1.55, 0.0, 1.0), 3.4) * crackZone * (0.35 + 0.65 * emberPulse);

        // Tight warm ember glow kissing the adjacent black char crust
        float fireBloom = exp(-pow(max(0.0, d) / 0.032, 1.7)) * (0.20 + 0.22 * emberPulse) * burnActive * baseAlpha;

        float heatLevel = clamp(emberCore * (0.52 + 0.45 * fireTurb + 0.35 * sparkle), 0.0, 1.0);
        float3 emberRGB = blackbodyFire(heatLevel) * (1.28 * emberCore);
        float3 crackRGB = blackbodyFire(0.35 + 0.40 * sparkle) * cracks;
        float3 bloomRGB = float3(0.92, 0.24, 0.03) * fireBloom * 0.48;

        // Combine scorched/charred card (premultiplied) + razor-sharp ember filament
        float3 paperPremul = (scorchedRGB + bloomRGB + crackRGB) * paperMask;
        float outAlpha = paperMask;

        float emberAlpha = clamp(emberCore * 1.10, 0.0, 1.0);
        float3 outPremul = paperPremul + emberRGB;
        outAlpha = clamp(max(outAlpha, emberAlpha * 0.90), 0.0, 1.0);

        // 4. RISING WISPY SMOKE + SPARSE DRIFTING GLOWING EMBERS IN THE BURNED-OUT WAKE (d < 0)
        if (d < 0.015 && baseAlpha > 0.02 && burnActive > 0.01) {
            float wake = smoothstep(-0.32, -0.012, d) * smoothstep(0.015, -0.020, d);
            float2 smokeUV = float2(uv.x * u.aspect, uv.y) * 5.0 + float2(sin(uv.y * 7.5 + u.time * 2.4) * 0.16, u.time * 1.75);
            float smokeN = fbm4(smokeUV);
            float smokeDensity = smoothstep(0.44, 0.84, smokeN) * wake * 0.28 * burnActive * baseAlpha;
            float3 smokeCol = mix(float3(0.11, 0.095, 0.088), float3(0.24, 0.17, 0.12), fireTurb * 0.45);
            outPremul += smokeCol * smokeDensity;
            outAlpha = clamp(outAlpha + smokeDensity, 0.0, 1.0);

            // Drifting embers & dark ash flakes rising out of the active holes
            float2 sparkGrid = float2(uv.x * u.aspect, uv.y + u.time * 0.38) * 24.0;
            float2 cell = floor(sparkGrid);
            float2 fpos = fract(sparkGrid);
            float2 rnd = hash22(cell + float2(u.seed * 13.0, 7.0));
            if (rnd.x > 0.78) {
                float2 center = 0.2 + 0.6 * rnd;
                center.x += sin(u.time * (3.8 + rnd.y * 4.5) + rnd.x * 20.0) * 0.14;
                float dist = length(fpos - center);
                float sparkSize = mix(0.055, 0.12, fract(rnd.x * 19.3));
                float dotMask = smoothstep(sparkSize, sparkSize * 0.18, dist) * wake * burnActive * baseAlpha;
                if (dotMask > 0.005) {
                    bool isEmber = fract(rnd.y * 11.7) > 0.42;
                    if (isEmber) {
                        float3 sCol = blackbodyFire(0.45 + 0.50 * fract(rnd.x * 7.1 + u.time * 0.9)) * 1.25;
                        outPremul += sCol * dotMask;
                        outAlpha = clamp(outAlpha + dotMask * 0.82, 0.0, 1.0);
                    } else {
                        float3 ashCol = float3(0.07, 0.055, 0.05);
                        outPremul += ashCol * dotMask * 0.80;
                        outAlpha = clamp(outAlpha + dotMask * 0.72, 0.0, 1.0);
                    }
                }
            }
        }

        return float4(clamp(outPremul, 0.0, 1.8), clamp(outAlpha, 0.0, 1.0));
    }
    """
}

// MARK: - Live 120fps CAMetalLayer NSView for FloatingStickyNoteView

/// Transparent CAMetalLayer-backed NSView rendering `MetalPaperBurnEngine` at native 120fps.
@MainActor
final class MetalPaperBurnNSView: NSView {
    let metalLayer = CAMetalLayer()
    private var sourceTexture: MTLTexture?
    private var startedAt: CFTimeInterval?
    private var seed: Float = 1.37
    private var frameTimer: Timer?
    private var completed = false
    var onFinished: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        metalLayer.device = MetalPaperBurnEngine.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.presentsWithTransaction = false
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        // Official AppKit layer-hosting setup: assign `layer` via `makeBackingLayer()` + `wantsLayer = true`.
        layer = metalLayer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDrawableSize()
        renderFrame()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncDrawableSize()
        renderFrame()
    }

    override func layout() {
        super.layout()
        syncDrawableSize()
    }

    private func syncDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        metalLayer.frame = bounds
        let targetW = max(1, (bounds.width * scale).rounded())
        let targetH = max(1, (bounds.height * scale).rounded())
        if metalLayer.drawableSize.width != targetW || metalLayer.drawableSize.height != targetH {
            metalLayer.drawableSize = CGSize(width: targetW, height: targetH)
        }
    }

    func startBurn(snapshot: CGImage, seed: Float, onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
        self.seed = seed
        self.completed = false
        self.sourceTexture = MetalPaperBurnEngine.shared.makeTexture(from: snapshot)
        // Defer `startedAt` until the view has real non-zero layout bounds so frame 0 starts cleanly.
        self.startedAt = (bounds.width > 4 && bounds.height > 4) ? CACurrentMediaTime() : nil
        syncDrawableSize()
        renderFrame()

        frameTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderFrame() }
        }
        RunLoop.main.add(t, forMode: .common)
        frameTimer = t
    }

    func stop() {
        frameTimer?.invalidate()
        frameTimer = nil
    }

    deinit {
        frameTimer?.invalidate()
    }

    private func renderFrame() {
        guard !completed else { return }
        guard bounds.width > 4, bounds.height > 4 else { return }
        syncDrawableSize()

        let now = CACurrentMediaTime()
        if startedAt == nil { startedAt = now }
        let elapsed = now - (startedAt ?? now)
        let rawProgress = Float(min(max(elapsed / MetalPaperBurnEngine.duration, 0), 1))

        if let queue = MetalPaperBurnEngine.shared.commandQueue,
           let pipeline = MetalPaperBurnEngine.shared.pipelineState,
           let sampler = MetalPaperBurnEngine.shared.samplerState,
           let srcTex = sourceTexture,
           let drawable = metalLayer.nextDrawable(),
           let cmd = queue.makeCommandBuffer() {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = drawable.texture
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            rp.colorAttachments[0].storeAction = .store

            var u = MetalPaperBurnEngine.Uniforms(
                progress: rawProgress,
                time: Float(elapsed),
                aspect: Float(max(1, bounds.width) / max(1, bounds.height)),
                seed: seed,
                cornerRadiusNorm: 0
            )

            if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(pipeline)
                enc.setFragmentTexture(srcTex, index: 0)
                enc.setFragmentSamplerState(sampler, index: 0)
                enc.setFragmentBytes(&u, length: MemoryLayout<MetalPaperBurnEngine.Uniforms>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            cmd.present(drawable)
            cmd.commit()
        }

        if elapsed >= MetalPaperBurnEngine.duration + 0.04 {
            completed = true
            stop()
            onFinished?()
        }
    }
}

/// Captures the live host NSView pixels right when burn starts and runs the 120fps Metal burn shader.
struct MetalPaperBurnOverlay: NSViewRepresentable {
    let snapshot: CGImage
    let seed: Float
    let onFinished: () -> Void

    func makeNSView(context: Context) -> MetalPaperBurnNSView {
        let v = MetalPaperBurnNSView(frame: .zero)
        v.startBurn(snapshot: snapshot, seed: seed, onFinished: onFinished)
        return v
    }

    func updateNSView(_ nsView: MetalPaperBurnNSView, context: Context) {}

    static func dismantleNSView(_ nsView: MetalPaperBurnNSView, coordinator: ()) {
        nsView.stop()
    }
}

/// Invisible NSView anchor placed on the sticky card to report live window size & backing scale
/// (used by SwiftUI `ImageRenderer` to capture a guaranteed non-blank Retina snapshot).
struct StickySnapshotAnchor: NSViewRepresentable {
    let onMetricsReady: (@escaping () -> (size: CGSize, scale: CGFloat)?) -> Void

    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> AnchorView {
        let v = AnchorView(frame: .zero)
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.clear.cgColor
        DispatchQueue.main.async { [weak v] in
            onMetricsReady { [weak v] in
                guard let v, let target = v.superview ?? v.window?.contentView else { return nil }
                let size = target.bounds.size
                guard size.width > 8, size.height > 8 else { return nil }
                let scale = target.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
                return (size, scale)
            }
        }
        return v
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {}
}
