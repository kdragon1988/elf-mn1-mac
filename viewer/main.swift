// ELF-MN1 立体表示の試作。本体センサーの瞳位置に追従する（T で固定視点と切り替え）。
// 4K画面の中央 1080x2160 にだけ描き、左右の目の映像をサブピクセル単位の斜め縞で織り込む。
// 値は params.json（引数で指定）を0.2秒ごとに読み直す。対象の画面が外れたら自動で終了する。
// キー: ←→ pitch、↑↓ slant、[ ] offset、- = gap、1 赤/青、2 白/黒、3 全面白、4 立体シーン、S 左右入れ替え、
//       , . 先読み時間、; ' 混色防止の帯の幅、
//       T 追従の入切、H 左右方向の符号反転、V 上下方向の符号反転、Shiftで微調整、Escで終了。
import Cocoa
import MetalKit

struct Params: Codable {
    var pitch: Float   // 縞の横周期（ピクセル）
    var slant: Float   // 1行下がるごとの横ずれ（ピクセル）
    var offset: Float  // 位相（0〜1）
    var duty: Float    // 左目側に割り当てる割合
    var mode: Int32    // 0:赤/青 1:白/黒 2:全面白 3:立体シーン
    var swap: Int32    // 1で左右入れ替え
    var eyeZ: Float    // 視距離(mm)
    var ipd: Float     // 瞳孔間距離(mm)
    var gap: Float     // 縞の面と画素面の距離(mm)。追従時の位相計算に使う
    var unit: Float    // センサーの値1あたりの長さ(mm)
    var signH: Float   // センサーの左右方向の符号(±1)
    var signV: Float   // センサーの上下方向の符号(±1)
    var track: Int32   // 1で瞳位置に追従
    var cx: Float      // 左右方向の原点補正(mm)
    var cy: Float      // 上下方向の原点補正(mm)
    var lead: Float    // 瞳位置を先読みする時間(ms)。表示の遅れを打ち消す
    var guardBand: Float   // 両目のどちらにも近い画素を黒くする幅（位相、0で無効）
}
struct Uniforms {
    var p: Params; var time: Float; var x0: Float; var w: Float; var h: Float
    var lx: Float; var ly: Float; var lz: Float   // 左目(mm、画面中心が原点、+xが右、+yが上、+zが手前)
    var rx: Float; var ry: Float; var rz: Float   // 右目
    var live: Int32                               // 1なら瞳位置で描く
    var ex: Float; var ey: Float; var ez: Float   // 両目の中点（画素単位、縞の式用）
}

let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct P { float pitch; float slant; float offset; float duty; int mode; int swap; float eyeZ; float ipd; float gap; float unit; float signH; float signV; int track; float cx; float cy; float lead; float guardBand; float time; float x0; float w; float h; float lx; float ly; float lz; float rx; float ry; float rz; int live; float ex; float ey; float ez; };
struct V { float4 pos [[position]]; };
vertex V vmain(uint vid [[vertex_id]]) {
    float2 p[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };
    V o; o.pos = float4(p[vid], 0, 1); return o;
}
// 縞の周波数（1/画素）、縞の面までの距離（画素）、位相、色ごとの位相差
constant float WEAVE_KX = 0.37588687, WEAVE_KY = 0.07742253, WEAVE_G = 7.74483, WEAVE_PHASE = 0.3331, WEAVE_STEP = 0.2029;
static float ph(float x, float y, float c, P u) {
    return fract((x + c / 3.0 + y * u.slant) / u.pitch + u.offset);
}
// 瞳位置 e(mm) から見たときの縞の位相。縞の面は画素面の gap(mm) 奥にあるとして、視線を延長した先で位相を取る。
static float pht(float lx, float y, float c, float3 e, P u) {
    float mm = 68.04 / u.w;
    float k = u.gap / e.z;
    float ux = lx + c / 3.0 - u.w * 0.5, vy = y - u.h * 0.5;
    float up = ux * (1.0 + k) - (e.x / mm) * k;
    float vp = vy * (1.0 + k) + (e.y / mm) * k;
    return fract((up + vp * u.slant) / u.pitch + u.offset);
}
static float3 rotY(float3 v, float a) { float c = cos(a), s = sin(a); return float3(c*v.x + s*v.z, v.y, -s*v.x + c*v.z); }
static float3 rotX(float3 v, float a) { float c = cos(a), s = sin(a); return float3(v.x, c*v.y - s*v.z, s*v.y + c*v.z); }
// 画面中心が原点、単位mm、+zが手前。目の位置 eye から画面上の点 sp を通る視線で場面を描く。
static float3 scene(float3 eye, float3 sp, P u) {
    float3 rd = normalize(sp - eye);
    float3 col = float3(0.03);
    // 奥の壁（z=-45）の市松模様
    float tw = (-45.0 - eye.z) / rd.z;
    float3 hw = eye + rd * tw;
    if (abs(hw.x) < 60.0 && abs(hw.y) < 110.0) {
        float c = fmod(floor(hw.x / 12.0) + floor(hw.y / 12.0) + 64.0, 2.0);
        col = mix(float3(0.10, 0.12, 0.20), float3(0.22, 0.26, 0.40), c);
    }
    // 手前に浮く回転立方体（中心 z=+12、一辺26mm）
    float3 cc = float3(0, 8, 12);
    float a = u.time * 0.7, b = 0.5;
    float3 ro = rotX(rotY(eye - cc, a), b), d = rotX(rotY(rd, a), b);
    float3 inv = 1.0 / d;
    float3 t0 = (float3(-13.0) - ro) * inv, t1 = (float3(13.0) - ro) * inv;
    float3 tmin = min(t0, t1), tmax = max(t0, t1);
    float tn = max(max(tmin.x, tmin.y), tmin.z), tf = min(min(tmax.x, tmax.y), tmax.z);
    if (tn < tf && tn > 0.0) {
        float3 n = float3(tmin.x >= tn ? 1.0 : 0.0, (tmin.y >= tn && tmin.x < tn) ? 1.0 : 0.0, (tmin.z >= tn && tmin.x < tn && tmin.y < tn) ? 1.0 : 0.0);
        float3 base = n.x * float3(1.0, 0.35, 0.25) + n.y * float3(0.3, 0.9, 0.4) + n.z * float3(0.3, 0.5, 1.0);
        float3 hp = ro + d * tn;
        float3 q = abs(hp) / 13.0;
        float edge = max(max(min(q.x, q.y), min(q.y, q.z)), min(q.x, q.z));
        col = base * (edge > 0.9 ? 1.3 : 0.85);
    }
    // 奥に小さな球（z=-25）
    float3 sc = float3(-18, -45, -25);
    float3 oc = eye - sc; float bq = dot(oc, rd); float cq = dot(oc, oc) - 81.0; float disc = bq*bq - cq;
    if (disc > 0.0) { float ts = -bq - sqrt(disc); float3 nn = normalize(eye + rd*ts - sc); if (ts > 0.0 && (tn >= tf || ts < tn)) col = float3(1.0, 0.85, 0.2) * (0.35 + 0.65 * max(0.0, dot(nn, normalize(float3(0.4, 0.6, 0.7))))); }
    return clamp(col, 0.0, 1.0);
}
fragment float4 fmain(V in [[stage_in]], constant P &u [[buffer(0)]]) {
    float x = floor(in.pos.x), y = floor(in.pos.y);
    float lx = x - u.x0;
    if (lx < 0.0 || lx >= u.w) return float4(0, 0, 0, 1);
    float3 f = float3(ph(lx, y, 0, u), ph(lx, y, 1, u), ph(lx, y, 2, u));
    bool3 left = f < float3(u.duty);
    bool3 dark = bool3(false);
    float3 el = float3(-u.ipd * 0.5, 0, u.eyeZ), er = float3(u.ipd * 0.5, 0, u.eyeZ);
    if (u.live != 0) {
        el = float3(u.lx, u.ly, u.lz); er = float3(u.rx, u.ry, u.rz);
        // 純正ランタイムの出力（画面200枚と瞳位置の同時記録）に当てはめた縞の式。analysis/weave.json 参照。
        float s = WEAVE_G / u.ez;
        float base = WEAVE_KX * (lx * (1.0 + s) - s * u.ex) + WEAVE_KY * (y * (1.0 + s) - s * u.ey) + WEAVE_PHASE + u.offset;
        float3 f3 = fract(base + float3(0.0, WEAVE_STEP, 2.0 * WEAVE_STEP));
        left = f3 < float3(0.5);
        float3 edge = min(min(f3, abs(f3 - 0.5)), 1.0 - f3);
        dark = edge < float3(u.guardBand * 0.5);
    }
    if (u.swap != 0) left = !left;
    if (u.mode == 2) return float4(1, 1, 1, 1);
    if (u.mode == 1) return float4(left.x ? 1.0 : 0.0, left.y ? 1.0 : 0.0, left.z ? 1.0 : 0.0, 1);
    if (u.mode == 0) return float4((left.x && !dark.x) ? 1.0 : 0.0, 0, (left.z || dark.z) ? 0.0 : 1.0, 1);
    float mm = 68.04 / u.w;
    float3 sp = float3((lx + 0.5 - u.w * 0.5) * mm, (u.h * 0.5 - y - 0.5) * mm, 0);
    float3 cl = scene(el, sp, u);
    float3 cr = scene(er, sp, u);
    float3 outc = float3(left.x ? cl.x : cr.x, left.y ? cl.y : cr.y, left.z ? cl.z : cr.z);
    return float4(dark.x ? 0.0 : outc.x, dark.y ? 0.0 : outc.y, dark.z ? 0.0 : outc.z, 1);
}
"""
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let paramsURL: URL
    var params: Params
    var lastLoad = Date.distantPast
    var lastStatus = Date.distantPast
    let start = Date()
    let tracker: EyeTracker?
    static let staleAfter: TimeInterval = 0.5   // これより古い瞳位置は使わず固定視点に戻す

    init(view: MTKView, paramsURL: URL) throws {
        device = view.device!
        queue = device.makeCommandQueue()!
        let lib = try device.makeLibrary(source: shaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "vmain")
        desc.fragmentFunction = lib.makeFunction(name: "fmain")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        self.paramsURL = paramsURL
        params = Params(pitch: 2.683, slant: 0.2057, offset: 0, duty: 0.5, mode: 3, swap: 0, eyeZ: 400, ipd: 63,
                        gap: 3.97, unit: 0.063, signH: -1, signV: 1, track: 1, cx: -34.02, cy: -68.04, lead: 15, guardBand: 0.06)
        do { tracker = try EyeTracker() } catch {
            tracker = nil
            FileHandle.standardError.write("瞳位置の受信を開始できません（固定視点で続行）: \(error)\n".data(using: .utf8)!)
        }
        super.init()
        load()
    }

    func load() {
        lastLoad = Date()
        guard let data = try? Data(contentsOf: paramsURL),
              let p = try? JSONDecoder().decode(Params.self, from: data) else { return }
        params = p
    }

    func save() {
        let enc = JSONEncoder()
        guard let data = try? enc.encode(params) else { return }
        do { try data.write(to: paramsURL, options: .atomic) }
        catch { FileHandle.standardError.write("params保存に失敗: \(error)\n".data(using: .utf8)!) }
        print(String(format: "pitch=%.5f slant=%.5f offset=%.4f gap=%.3f mode=%d swap=%d track=%d signH=%.0f signV=%.0f lead=%.0f guard=%.2f",
                     params.pitch, params.slant, params.offset, params.gap, params.mode, params.swap, params.track, params.signH, params.signV, params.lead, params.guardBand))
        fflush(stdout)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        print("drawable \(Int(size.width))x\(Int(size.height))"); fflush(stdout)
    }

    func draw(in view: MTKView) {
        if Date().timeIntervalSince(lastLoad) > 0.2 { load() }
        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        let w = Float(view.drawableSize.width), h = Float(view.drawableSize.height)
        let aw = min(w, (h / 2).rounded())
        let eyes = currentEyes()
        var p = Uniforms(p: params, time: Float(Date().timeIntervalSince(start)), x0: ((w - aw) / 2).rounded(), w: aw, h: h,
                         lx: eyes?.left.x ?? 0, ly: eyes?.left.y ?? 0, lz: eyes?.left.z ?? 0,
                         rx: eyes?.right.x ?? 0, ry: eyes?.right.y ?? 0, rz: eyes?.right.z ?? 0, live: eyes == nil ? 0 : 1,
                         ex: eyes?.mid.x ?? 0, ey: eyes?.mid.y ?? 0, ez: eyes?.mid.z ?? 1)
        reportStatus(eyes)
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&p, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}

extension Renderer {
    /// センサーの値を画面中心が原点の mm に直す。センサーの y が左右方向、x が上下方向で、原点は画面の角（cx, cy で中心へ移す）。
    func toScreen(_ raw: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(params.signH * (raw.y * params.unit + params.cx),
              params.signV * (raw.x * params.unit + params.cy),
              raw.z * params.unit)
    }

    /// 縞の式で使う瞳の座標（画素単位、画像の左上基準）。原点の値は純正出力への当てはめで決めたもの。
    static let weaveOriginX: Float = 1080, weaveOriginY: Float = 922
    func toWeave(_ raw: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(Renderer.weaveOriginX - raw.y, Renderer.weaveOriginY + raw.x, raw.z)
    }

    func currentEyes() -> (left: SIMD3<Float>, right: SIMD3<Float>, mid: SIMD3<Float>)? {
        guard params.track != 0, let s = tracker?.latest(leadSeconds: Double(params.lead) / 1000),
              Date().timeIntervalSince(s.receivedAt) < Renderer.staleAfter else { return nil }
        let a = toScreen(s.a), b = toScreen(s.b)
        let mid = toWeave((s.a + s.b) * 0.5)
        return a.x <= b.x ? (a, b, mid) : (b, a, mid)
    }

    func reportStatus(_ eyes: (left: SIMD3<Float>, right: SIMD3<Float>, mid: SIMD3<Float>)?) {
        guard Date().timeIntervalSince(lastStatus) > 1.0 else { return }
        lastStatus = Date()
        let st: (frames: Int, lost: Int) = tracker?.stats() ?? (frames: 0, lost: 0)
        if let e = eyes {
            print(String(format: "eyes L(%.0f,%.0f,%.0f) R(%.0f,%.0f,%.0f) mm  frames=%d lost=%d",
                         e.left.x, e.left.y, e.left.z, e.right.x, e.right.y, e.right.z, st.frames, st.lost))
        } else {
            print("eyes なし（固定視点） frames=\(st.frames) lost=\(st.lost)")
        }
        fflush(stdout)
    }
}

final class KeyView: MTKView {
    var renderer: Renderer?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        guard let r = renderer else { return }
        let fine: Float = e.modifierFlags.contains(.shift) ? 0.1 : 1
        var p = r.params
        switch e.keyCode {
        case 53: NSApp.terminate(nil)
        case 123: p.pitch -= 0.002 * fine
        case 124: p.pitch += 0.002 * fine
        case 125: p.slant -= 0.001 * fine
        case 126: p.slant += 0.001 * fine
        case 33: p.offset -= 0.02 * fine
        case 30: p.offset += 0.02 * fine
        case 18: p.mode = 0
        case 19: p.mode = 1
        case 20: p.mode = 2
        case 21: p.mode = 3
        case 1: p.swap = 1 - p.swap
        case 17: p.track = 1 - p.track
        case 4: p.signH = -p.signH
        case 9: p.signV = -p.signV
        case 27: p.gap -= 0.05 * fine
        case 24: p.gap += 0.05 * fine
        case 43: p.lead = max(0, p.lead - 5 * fine)          // ,
        case 47: p.lead += 5 * fine                           // .
        case 41: p.guardBand = max(0, p.guardBand - 0.02 * fine)   // ;
        case 39: p.guardBand = min(0.4, p.guardBand + 0.02 * fine) // '
        default: return
        }
        r.params = p
        r.save()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let targetName = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "SR Display MN"
guard let screen = NSScreen.screens.first(where: { $0.localizedName == targetName }) else {
    FileHandle.standardError.write("画面「\(targetName)」が見つかりません: \(NSScreen.screens.map { $0.localizedName })\n".data(using: .utf8)!)
    exit(1)
}
let paramsPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "params.json"
// 枠なしウインドウは既定ではキー入力を受け取れないので、受け取れるようにする。
final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
let window = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.level = .screenSaver
window.setFrame(screen.frame, display: true)
let view = KeyView(frame: NSRect(origin: .zero, size: screen.frame.size), device: MTLCreateSystemDefaultDevice())
view.colorPixelFormat = .bgra8Unorm
view.colorspace = nil
view.preferredFramesPerSecond = 60
view.layer?.contentsScale = screen.backingScaleFactor
do {
    let renderer = try Renderer(view: view, paramsURL: URL(fileURLWithPath: paramsPath))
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
