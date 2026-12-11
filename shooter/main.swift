// ELF-MN1 用の縦シューティングのサンプル。奥へ伸びる通路を、本体センサーの瞳位置に追従する立体表示で描く。
// 操作: 矢印キー（または WASD）で移動、弾は自動で出る。[ ] で立体の強さ、Esc で終了。対象の画面が外れたら自動で終了する。
// ビルド: swiftc -O main.swift game.swift ../viewer/tracker.swift -o shooter
import Cocoa
import MetalKit

let shaderSource = """
#include <metal_stdlib>
using namespace metal;
#define MAXB 64
#define MAXT 12
struct U {
    float4 eyeL; float4 eyeR;      // 目の位置(mm、画面中心が原点、+x右、+y上、+z手前)
    float4 mid;                    // 縞の式用の両目の中点(画素単位) と、混色防止の帯の幅
    float4 view;                   // time, x0, w, h
    float4 state;                  // scroll, flash, 楕円体の数, 影を落とす楕円体の数
    float4 counts;                 // 塔の数, 背景の立体の強さ（左右の視点の開き。1 で実際の目の間隔）, 自機の楕円体の数（先頭から）, 自機の見た目を持ち上げた量の y
    float4 pos[MAXB]; float4 rad[MAXB]; float4 col[MAXB];
    float4 boxC[MAXT]; float4 boxH[MAXT];
};
struct V { float4 pos [[position]]; };
vertex V vmain(uint vid [[vertex_id]]) {
    float2 p[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };
    V o; o.pos = float4(p[vid], 0, 1); return o;
}
// 純正ランタイムの出力に当てはめた縞の式（analysis/weave.json）
constant float WEAVE_KX = 0.37588687, WEAVE_KY = 0.07742253, WEAVE_G = 7.74483, WEAVE_PHASE = 0.3331, WEAVE_STEP = 0.2029;
// ゲーム世界は画面に対して 68 度倒してある（画面の上ほど奥になる）。WORLD_SCALE は世界の 1 が画面の何 mm かで、奥行きが深くなりすぎないよう縮めている
constant float TILT_S = 0.92718, TILT_C = 0.37461, WORLD_SCALE = 0.6;
constant float WALL = 54.0, WALL_H = 46.0;
constant float3 HORIZON = float3(0.42, 0.08, 0.45);
static float3 rotW(float3 v) { return float3(v.x, TILT_C * v.y - TILT_S * v.z, TILT_S * v.y + TILT_C * v.z); }
static float3 toW(float3 p) { return rotW(p - float3(0, -60, 30)) / WORLD_SCALE + float3(0, -60, 25); }
// 進行方向に沿う線（流れても動かない）ははっきり、横切る線（手前で速く流れてチラつく）は間隔を広く、太く淡くする
static float alongLine(float v, float cell) { return smoothstep(0.455, 0.5, abs(fract(v / cell) - 0.5)); }
static float crossBand(float v, float cell) { return smoothstep(0.42, 0.5, abs(fract(v / cell) - 0.5)) * 0.3; }

static float3 trace(float3 ro, float3 rd, constant U &u) {
    float scroll = u.state.x;
    int nb = int(u.state.z), ns = int(u.state.w), nt = int(u.counts.x), np = int(u.counts.z);
    float best = 1e9;
    float3 col = mix(float3(0.01, 0.0, 0.04), HORIZON, exp(-abs(rd.z) * 7.0));
    float3 hit = ro + rd * 1e4;
    if (rd.z < 0.0) {                                   // 地面
        float t = -ro.z / rd.z; float3 p = ro + rd * t;
        best = t; hit = p;
        if (abs(p.x) <= WALL) {
            float sh = 1.0;
            for (int i = 0; i < ns; i++) {
                if (u.col[i].w > 0.5) continue;
                float2 c2 = u.pos[i].xy - (i < np ? float2(0.0, u.counts.w) : float2(0.0));   // 自機の影は持ち上げる前の位置に落とす
                float d = length((p.xy - c2) / (u.rad[i].xy * 1.3));
                sh *= mix(0.25, 1.0, smoothstep(0.5, 1.1, d));
            }
            col = (float3(0.03, 0.05, 0.13) + max(alongLine(p.x, 27.0), crossBand(p.y + scroll, 110.0)) * float3(0.1, 0.65, 0.9)) * sh;
        } else col = float3(0.005, 0.0, 0.02);
    }
    for (int s = -1; s <= 1; s += 2) {                  // 左右の壁
        float t = (float(s) * WALL - ro.x) / rd.x;
        if (t > 0.0 && t < best) {
            float3 p = ro + rd * t;
            if (p.z >= 0.0 && p.z <= WALL_H) {
                best = t; hit = p;
                col = float3(0.07, 0.02, 0.11) + max(alongLine(p.z, WALL_H / 3.0), crossBand(p.y + scroll, 110.0)) * float3(0.9, 0.2, 0.75);
            }
        }
    }
    for (int i = 0; i < nt; i++) {                      // 塔
        float3 inv = 1.0 / rd;
        float3 t0 = (u.boxC[i].xyz - u.boxH[i].xyz - ro) * inv, t1 = (u.boxC[i].xyz + u.boxH[i].xyz - ro) * inv;
        float3 tmin = min(t0, t1), tmax = max(t0, t1);
        float tn = max(max(tmin.x, tmin.y), tmin.z), tf = min(min(tmax.x, tmax.y), tmax.z);
        if (tn < tf && tn > 0.0 && tn < best) {
            best = tn; hit = ro + rd * tn;
            float3 q = abs(hit - u.boxC[i].xyz) / u.boxH[i].xyz;
            float shade = q.z > 0.999 ? 1.0 : (q.x > 0.999 ? 0.45 : 0.7);
            float edge = max(max(min(q.x, q.y), min(q.y, q.z)), min(q.x, q.z));
            col = float3(0.16, 0.10, 0.30) * shade + (edge > 0.9 ? float3(0.2, 0.9, 1.0) : float3(0.0));
        }
    }
    float3 L = normalize(float3(-0.3, -0.45, 0.85));
    for (int i = np; i < nb; i++) {                     // 敵、弾、火花（自機は traceShip で別に描く）
        float3 r = u.rad[i].xyz;
        float3 oc = (ro - u.pos[i].xyz) / r, d = rd / r;
        float a = dot(d, d), b = dot(oc, d), c = dot(oc, oc) - 1.0;
        float disc = b * b - a * c;
        if (disc > 0.0) {
            float t = (-b - sqrt(disc)) / a;
            if (t > 0.0 && t < best) {
                best = t; hit = ro + rd * t;
                float3 n = normalize((hit - u.pos[i].xyz) / (r * r));
                float3 base = u.col[i].xyz;
                if (u.col[i].w > 0.5) col = base * 1.3;
                else col = base * (0.22 + 0.78 * max(0.0, dot(n, L))) + pow(max(0.0, dot(reflect(rd, n), L)), 24.0) * 0.6
                           + pow(1.0 - max(0.0, dot(n, -rd)), 3.0) * base * 0.5;
            }
        }
    }
    col = mix(col, HORIZON, smoothstep(200.0, 640.0, hit.y));     // 遠くほど霞む
    for (int i = np; i < nb; i++) {                     // 光るものの光彩
        if (u.col[i].w < 0.5) continue;
        float3 r = u.rad[i].xyz * 2.2;
        float3 oc = (ro - u.pos[i].xyz) / r, d = rd / r;
        float tc = -dot(oc, d) / dot(d, d);
        if (tc > 0.0 && tc < best + 2.0) { float3 m = oc + d * tc; col += u.col[i].xyz * exp(-dot(m, m) * 2.5) * 0.7; }
    }
    return clamp(col + u.state.y * float3(0.6, 0.05, 0.05), 0.0, 1.0);
}

// 自機だけを描く。rgb と、当たったかどうか（a）を返す。背景より強い立体で描いて手前に浮かせるために分けてある。
static float4 traceShip(float3 ro, float3 rd, constant U &u) {
    int np = int(u.counts.z);
    float best = 1e9; float4 outc = float4(0);
    float3 L = normalize(float3(-0.3, -0.45, 0.85));
    float3 glow = float3(0);
    for (int i = 0; i < np; i++) {
        float3 r = u.rad[i].xyz;
        float3 oc = (ro - u.pos[i].xyz) / r, d = rd / r;
        float a = dot(d, d), b = dot(oc, d), c = dot(oc, oc) - 1.0;
        float disc = b * b - a * c;
        if (u.col[i].w > 0.5) { float3 m = (oc + d * (-b / a)) / 2.2; glow += u.col[i].xyz * exp(-dot(m, m) * 2.5) * 0.7; }
        if (disc <= 0.0) continue;
        float t = (-b - sqrt(disc)) / a;
        if (t <= 0.0 || t >= best) continue;
        best = t;
        float3 n = normalize((ro + rd * t - u.pos[i].xyz) / (r * r));
        float3 base = u.col[i].xyz;
        float3 c3 = u.col[i].w > 0.5 ? base * 1.3
            : base * (0.22 + 0.78 * max(0.0, dot(n, L))) + pow(max(0.0, dot(reflect(rd, n), L)), 24.0) * 0.6 + pow(1.0 - max(0.0, dot(n, -rd)), 3.0) * base * 0.5;
        outc = float4(c3, 1.0);
    }
    return float4(outc.rgb + glow * (1.0 - outc.a), max(outc.a, min(1.0, length(glow))));
}

fragment float4 fmain(V in [[stage_in]], constant U &u [[buffer(0)]]) {
    float x = floor(in.pos.x), y = floor(in.pos.y);
    float w = u.view.z, h = u.view.w;
    float lx = x - u.view.y;
    if (lx < 0.0 || lx >= w) return float4(0, 0, 0, 1);
    float s = WEAVE_G / u.mid.z;
    float base = WEAVE_KX * (lx * (1.0 + s) - s * u.mid.x) + WEAVE_KY * (y * (1.0 + s) - s * u.mid.y) + WEAVE_PHASE;
    float3 f3 = fract(base + float3(0.0, WEAVE_STEP, 2.0 * WEAVE_STEP));
    bool3 left = f3 < float3(0.5);
    float3 edge = min(min(f3, abs(f3 - 0.5)), 1.0 - f3);
    bool3 dark = edge < float3(u.mid.w * 0.5);
    float mm = 68.04 / w;
    float3 sp = toW(float3((lx + 0.5 - w * 0.5) * mm, (h * 0.5 - y - 0.5) * mm, 0));
    // 奥行きの深い場面をそのまま描くと左右の絵のずれが大きすぎて重ねて見られないので、視点の開きを縮める。
    // 頭を動かしたときの見え方（両目の中点）は実際のまま。
    float3 em = (u.eyeL.xyz + u.eyeR.xyz) * 0.5;
    float3 el = toW(mix(em, u.eyeL.xyz, u.counts.y)), er = toW(mix(em, u.eyeR.xyz, u.counts.y));
    float3 cl = trace(el, normalize(sp - el), u);
    float3 cr = trace(er, normalize(sp - er), u);
    float3 fl = toW(u.eyeL.xyz), fr = toW(u.eyeR.xyz);            // 自機は実際の目の位置で描く
    float4 sl = traceShip(fl, normalize(sp - fl), u), sr = traceShip(fr, normalize(sp - fr), u);
    cl = clamp(mix(cl, sl.rgb, sl.a), 0.0, 1.0); cr = clamp(mix(cr, sr.rgb, sr.a), 0.0, 1.0);
    float3 o = float3(left.x ? cl.x : cr.x, left.y ? cl.y : cr.y, left.z ? cl.z : cr.z);
    return float4(dark.x ? 0.0 : o.x, dark.y ? 0.0 : o.y, dark.z ? 0.0 : o.z, 1);
}
"""

/// センサーの生の値から、描画に使う目の位置を作る。値は viewer/params.json で確認済みのもの。
struct EyeMapping {
    static let unit: Float = 0.063, centerX: Float = 34.02, centerY: Float = 68.04
    static let weaveOriginX: Float = 1080, weaveOriginY: Float = 922
    static let leadSeconds: TimeInterval = 0.015
    static let guardBand: Float = 0.06
    static let defaultA = SIMD3<Float>(1080, 10, 7100), defaultB = SIMD3<Float>(1080, 1070, 7100)

    static func millimetres(_ raw: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(-(raw.y * unit - centerX), raw.x * unit - centerY, raw.z * unit)
    }
    static func weave(_ raw: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(weaveOriginX - raw.y, weaveOriginY + raw.x, raw.z)
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    let tracker: EyeTracker?
    var input = Input()
    /// 立体の強さ。[ ] キーで変える。
    private(set) var stereoStrength: Float = 0.4
    func adjustStereo(by delta: Float) {
        stereoStrength = min(1.0, max(0.05, stereoStrength + delta))
        print(String(format: "stereoStrength=%.2f", stereoStrength)); fflush(stdout)
    }
    private var game = Game()
    private var lastFrame = Date()
    private var lastStatus = Date.distantPast
    private let start = Date()
    private var heldEyes = (a: EyeMapping.defaultA, b: EyeMapping.defaultB)

    init(view: MTKView) throws {
        let device = view.device!
        queue = device.makeCommandQueue()!
        let lib = try device.makeLibrary(source: shaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "vmain")
        desc.fragmentFunction = lib.makeFunction(name: "fmain")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        do { tracker = try EyeTracker() } catch {
            tracker = nil
            FileHandle.standardError.write("瞳位置の受信を開始できません（正面固定で続行）: \(error)\n".data(using: .utf8)!)
        }
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// 顔を見失っている間は、最後に見えていた位置を使い続ける。
    private func currentEyes() -> (a: SIMD3<Float>, b: SIMD3<Float>) {
        if let s = tracker?.latest(leadSeconds: EyeMapping.leadSeconds) { heldEyes = (s.a, s.b) }
        return heldEyes
    }

    private func uniforms(width w: Float, height h: Float) -> [Float] {
        let raw = currentEyes()
        let a = EyeMapping.millimetres(raw.a), b = EyeMapping.millimetres(raw.b)
        let (l, r) = a.x <= b.x ? (a, b) : (b, a)
        let mid = EyeMapping.weave((raw.a + raw.b) * 0.5)
        let aw = min(w, (h / 2).rounded())
        let blobs = game.blobs(), towers = game.towerList()
        func pad<T>(_ items: [T], _ n: Int, _ f: (T) -> [Float]) -> [Float] {
            items.flatMap(f) + [Float](repeating: 0, count: (n - items.count) * 4)
        }
        let head: [Float] = [l.x, l.y, l.z, 0, r.x, r.y, r.z, 0, mid.x, mid.y, mid.z, EyeMapping.guardBand,
                             Float(Date().timeIntervalSince(start)), ((w - aw) / 2).rounded(), aw, h,
                             game.scroll, game.flash, Float(blobs.items.count), Float(blobs.solidCount),
                             Float(towers.count), stereoStrength, Float(blobs.playerCount), Game.shipLift.y]
        let positions: [Float] = pad(blobs.items, Game.maxBlobs) { [$0.position.x, $0.position.y, $0.position.z, 0] }
        let radii: [Float] = pad(blobs.items, Game.maxBlobs) { [$0.radii.x, $0.radii.y, $0.radii.z, 0] }
        let colors: [Float] = pad(blobs.items, Game.maxBlobs) { [$0.color.x, $0.color.y, $0.color.z, $0.color.w] }
        let centers: [Float] = pad(towers, Game.maxTowers) { [$0.center.x, $0.center.y, $0.center.z, 0] }
        let halves: [Float] = pad(towers, Game.maxTowers) { [$0.half.x, $0.half.y, $0.half.z, 0] }
        return [head, positions, radii, colors, centers, halves].flatMap { $0 }
    }

    func draw(in view: MTKView) {
        let now = Date()
        game.update(dt: Float(now.timeIntervalSince(lastFrame)), input: input)
        lastFrame = now
        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        let data = uniforms(width: Float(view.drawableSize.width), height: Float(view.drawableSize.height))
        enc.setRenderPipelineState(pipeline)
        data.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
        if now.timeIntervalSince(lastStatus) > 2 {
            lastStatus = now
            let st: (frames: Int, lost: Int) = tracker?.stats() ?? (frames: 0, lost: 0)
            print("score=\(game.score) eyeFrames=\(st.frames) lost=\(st.lost)"); fflush(stdout)
        }
    }
}

final class GameView: MTKView {
    var renderer: Renderer?
    override var acceptsFirstResponder: Bool { true }
    private func set(_ code: UInt16, _ down: Bool) {
        guard let r = renderer else { return }
        switch code {
        case 123, 0: r.input.left = down
        case 124, 2: r.input.right = down
        case 126, 13: r.input.up = down
        case 125, 1: r.input.down = down
        default: break
        }
    }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { NSApp.terminate(nil) }
        if e.keyCode == 33 { renderer?.adjustStereo(by: -0.05) }   // [
        if e.keyCode == 30 { renderer?.adjustStereo(by: 0.05) }    // ]
        set(e.keyCode, true)
    }
    override func keyUp(with e: NSEvent) { set(e.keyCode, false) }
}

/// 枠なしウインドウは既定ではキー入力を受け取れないので、受け取れるようにする。
final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let targetName = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "SR Display MN"
guard let screen = NSScreen.screens.first(where: { $0.localizedName == targetName }) else {
    FileHandle.standardError.write("画面「\(targetName)」が見つかりません: \(NSScreen.screens.map { $0.localizedName })\n".data(using: .utf8)!)
    exit(1)
}
let window = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.level = .screenSaver
window.setFrame(screen.frame, display: true)
let view = GameView(frame: NSRect(origin: .zero, size: screen.frame.size), device: MTLCreateSystemDefaultDevice())
view.colorPixelFormat = .bgra8Unorm
view.colorspace = nil
view.preferredFramesPerSecond = 60
view.layer?.contentsScale = screen.backingScaleFactor
do {
    let renderer = try Renderer(view: view)
    view.renderer = renderer
    view.delegate = renderer
} catch {
    FileHandle.standardError.write("初期化に失敗: \(error)\n".data(using: .utf8)!)
    exit(1)
}
window.contentView = view
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(view)
print("screen \(screen.localizedName) frame=\(screen.frame) scale=\(screen.backingScaleFactor)"); fflush(stdout)
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
    if !NSScreen.screens.contains(where: { $0.localizedName == targetName }) {
        view.renderer?.tracker?.stop()
        print("対象の画面が外れたので終了します"); fflush(stdout)
        NSApp.terminate(nil)
    }
}
app.activate(ignoringOtherApps: true)
app.run()
