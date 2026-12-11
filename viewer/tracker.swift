// ELF-MN1 本体のセンサーから瞳位置を受け取る。
// 1本目のシリアルにセンサー起動の命令（SET 20 ff / 1d 01 / 1e 01）を1回ずつ送り、
// 2本目のシリアルに流れてくる 40 バイトのフレーム（番号 3a）を読み続ける。
// 本体の DC IN に USB PD の AC アダプターがつながっていないと、瞳位置は出てこない。
import Foundation

struct EyeSample {
    var a: SIMD3<Float>      // 1つ目の点（センサーの生の値）
    var b: SIMD3<Float>      // 2つ目の点
    var counter: UInt32
    var deviceMillis: UInt32
    var receivedAt: Date
}

enum TrackerError: Error, CustomStringConvertible {
    case portsNotFound([String])
    case openFailed(String, Int32)
    case writeFailed(String, Int32)

    var description: String {
        switch self {
        case .portsNotFound(let found): return "ELF-MN1 のシリアルポートが2本見つかりません: \(found)"
        case .openFailed(let path, let code): return "\(path) を開けません (errno \(code))"
        case .writeFailed(let what, let code): return "\(what) の送信に失敗しました (errno \(code))"
        }
    }
}

final class EyeTracker {
    private static let frameLength = 40
    private static let header: [UInt8] = [0x59, 0x26, 0x01, 0x02, 0x3a, 0x01, 0x20]
    private static let startCommands: [(id: UInt8, value: UInt8)] = [(0x20, 0xff), (0x1d, 0x01), (0x1e, 0x01)]
    private static let commandGap: TimeInterval = 1.0
    private static let keepAliveInterval: TimeInterval = 1.0

    private let commandFD: Int32
    private let streamFD: Int32
    private let lock = NSLock()
    private var latestSample: EyeSample?
    private var history: [EyeSample] = []          // 速度の見積もり用（新しい順ではなく到着順）
    private static let historyLimit = 24
    private static let velocityWindowMillis: UInt32 = 40
    private var frameCount = 0
    private var lostCount = 0
    private var running = true

    init() throws {
        let found = (try? FileManager.default.contentsOfDirectory(atPath: "/dev"))?
            .filter { $0.hasPrefix("cu.usbmodem") }.sorted().map { "/dev/" + $0 } ?? []
        guard found.count >= 2 else { throw TrackerError.portsNotFound(found) }
        commandFD = try EyeTracker.openRaw(found[0])
        do { streamFD = try EyeTracker.openRaw(found[1]) } catch { close(commandFD); throw error }
        Thread.detachNewThread { [weak self] in self?.commandLoop() }
        Thread.detachNewThread { [weak self] in self?.streamLoop() }
    }

    deinit { stop() }

    func stop() {
        lock.lock(); let wasRunning = running; running = false; lock.unlock()
        if wasRunning { close(commandFD); close(streamFD) }
    }

    /// 最新の瞳位置。顔を見失っている間は最後に見えていた値を返す。
    /// leadSeconds > 0 のときは、直近の動きから求めた速度でその時間ぶん先の位置を見積もる。
    func latest(leadSeconds: TimeInterval = 0) -> EyeSample? {
        lock.lock(); defer { lock.unlock() }
        guard let now = latestSample else { return nil }
        guard leadSeconds > 0,
              let past = history.first(where: { now.deviceMillis &- $0.deviceMillis <= EyeTracker.velocityWindowMillis }),
              now.deviceMillis != past.deviceMillis else { return now }
        let dt = Float(now.deviceMillis &- past.deviceMillis) / 1000
        let ahead = Float(leadSeconds + Date().timeIntervalSince(now.receivedAt))
        let k = min(ahead, 0.1) / dt
        return EyeSample(a: now.a + (now.a - past.a) * k, b: now.b + (now.b - past.b) * k,
                         counter: now.counter, deviceMillis: now.deviceMillis, receivedAt: now.receivedAt)
    }

    func stats() -> (frames: Int, lost: Int) {
        lock.lock(); defer { lock.unlock() }
        return (frameCount, lostCount)
    }

    private var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    private static func openRaw(_ path: String) throws -> Int32 {
        let fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw TrackerError.openFailed(path, errno) }
        var tio = termios()
        tcgetattr(fd, &tio)
        cfmakeraw(&tio)
        tcsetattr(fd, TCSANOW, &tio)
        return fd
    }

    private static func frame(id: UInt8, op: UInt8, payload: [UInt8]) -> [UInt8] {
        let body: [UInt8] = [0x01, 0x00, id, op, UInt8(payload.count)] + payload
        let data = [UInt8(body.count + 1)] + body
        let sum = data.reduce(0) { ($0 + Int($1)) & 0xff }
        return [0x59] + data + [UInt8(sum)]
    }

    private func send(_ bytes: [UInt8], _ what: String) {
        let n = bytes.withUnsafeBytes { write(commandFD, $0.baseAddress, bytes.count) }
        if n != bytes.count { log("\(TrackerError.writeFailed(what, errno))") }
    }

    private func log(_ s: String) {
        FileHandle.standardError.write("[tracker] \(s)\n".data(using: .utf8)!)
    }

    /// センサーを起動し、その後は公式ソフトと同じ状態読み取り（GET 30）を毎秒送る。
    private func commandLoop() {
        for c in EyeTracker.startCommands {
            guard isRunning else { return }
            send(EyeTracker.frame(id: c.id, op: 0x01, payload: [c.value]), String(format: "SET %02x", c.id))
            Thread.sleep(forTimeInterval: EyeTracker.commandGap)
        }
        var scratch = [UInt8](repeating: 0, count: 4096)
        while isRunning {
            send(EyeTracker.frame(id: 0x30, op: 0x00, payload: [0xff]), "GET 30")
            Thread.sleep(forTimeInterval: EyeTracker.keepAliveInterval)
            _ = read(commandFD, &scratch, scratch.count)   // 応答は使わないので読み捨てる
        }
    }

    private func streamLoop() {
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while isRunning {
            var fds = pollfd(fd: streamFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fds, 1, 100)
            if ready < 0 && errno != EINTR { log("poll に失敗 (errno \(errno))"); return }
            guard ready > 0 else { continue }
            let n = read(streamFD, &chunk, chunk.count)
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                log("読み取りに失敗 (errno \(errno))。本体が外れた可能性があります"); return
            }
            if n == 0 { continue }
            buffer.append(contentsOf: chunk[0..<n])
            buffer = consume(buffer)
        }
    }

    /// buffer から完結したフレームを取り出し、残りを返す。
    private func consume(_ input: [UInt8]) -> [UInt8] {
        var i = 0
        let n = input.count
        let len = EyeTracker.frameLength
        while i + len <= n {
            if isEyeFrame(input, at: i) {
                store(input, at: i)
                i += len
            } else {
                i += 1
            }
        }
        return Array(input[i...])
    }

    private func isEyeFrame(_ d: [UInt8], at i: Int) -> Bool {
        for (k, h) in EyeTracker.header.enumerated() where d[i + k] != h { return false }
        var sum = 0
        for k in 1..<(EyeTracker.frameLength - 1) { sum = (sum + Int(d[i + k])) & 0xff }
        return UInt8(sum) == d[i + EyeTracker.frameLength - 1]
    }

    private func store(_ d: [UInt8], at i: Int) {
        func i32(_ k: Int) -> Int32 {
            let o = i + 7 + k * 4
            return Int32(bitPattern: UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24)
        }
        let v = (0..<8).map(i32)
        let plausible = v[0..<6].allSatisfy { abs($0) < 1_000_000 }
        let visible = plausible && v[2] > 0 && v[5] > 0
        lock.lock(); defer { lock.unlock() }
        frameCount += 1
        guard visible else { lostCount += 1; history = []; return }
        let sample = EyeSample(a: SIMD3(Float(v[0]), Float(v[1]), Float(v[2])),
                                 b: SIMD3(Float(v[3]), Float(v[4]), Float(v[5])),
                                 counter: UInt32(bitPattern: v[6]), deviceMillis: UInt32(bitPattern: v[7]),
                                 receivedAt: Date())
        latestSample = sample
        history = Array((history + [sample]).suffix(EyeTracker.historyLimit))
    }
}
