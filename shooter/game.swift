// 奥へ伸びる通路を進む縦シューティングの動き（描画は main.swift）。
// 座標はゲーム世界の mm。+x 右、+y 進行方向（画面では上かつ奥）、+z 地面からの高さ。自機と敵は高さ Game.flightHeight の面を飛ぶ。
import Foundation
import simd

/// 描画に渡す楕円体。color.w が 1 なら自発光。
struct Blob {
    var position: SIMD3<Float>
    var radii: SIMD3<Float>
    var color: SIMD4<Float>
}

/// 描画に渡す箱（地面から立つ塔）。
struct Tower {
    var center: SIMD3<Float>
    var half: SIMD3<Float>
}

struct Input {
    var left = false, right = false, up = false, down = false
}

private struct Enemy {
    var position: SIMD3<Float>
    var speed: Float
    var swayPhase: Float
    var swayWidth: Float
    var baseX: Float
    var radius: Float
    var hitPoints: Int
    var color: SIMD4<Float>
}

private struct Shot {
    var position: SIMD3<Float>
}

private struct Spark {
    var position: SIMD3<Float>
    var velocity: SIMD3<Float>
    var life: Float
    var color: SIMD4<Float>
}

struct Game {
    static let flightHeight: Float = 25
    static let wallX: Float = 54
    /// 自機の見た目だけを、見る人の方向（画面の手前）へ 22 mm ぶん持ち上げる量。当たり判定と影は元の位置のまま。
    static let shipLift = SIMD3<Float>(0, -34, 13.7)
    private static let shipScale: Float = 1.7
    static let maxBlobs = 64
    static let maxTowers = 12
    private static let playerLimitX: Float = 36
    private static let playerMinY: Float = -70, playerMaxY: Float = 90
    private static let playerSpeed: Float = 130
    private static let shotSpeed: Float = 560, shotInterval: Float = 0.11, shotMaxY: Float = 620
    private static let scrollSpeed: Float = 70
    private static let spawnY: Float = 720, despawnY: Float = -120
    private static let gravity: Float = 160
    private static let maxEnemies = 16, maxShots = 14, maxSparks = 26

    private(set) var player = SIMD3<Float>(0, -40, Game.flightHeight)
    private(set) var scroll: Float = 0
    private(set) var flash: Float = 0
    private(set) var score = 0
    private var bank: Float = 0
    private var invulnerable: Float = 0
    private var enemies: [Enemy] = []
    private var shots: [Shot] = []
    private var sparks: [Spark] = []
    private var towers: [Tower] = []
    private var shotTimer: Float = 0
    private var enemyTimer: Float = 1
    private var towerTimer: Float = 0
    private var time: Float = 0
    private var rng = SystemRandomNumberGenerator()

    private mutating func rand(_ lo: Float, _ hi: Float) -> Float { Float.random(in: lo...hi, using: &rng) }

    mutating func update(dt rawDt: Float, input: Input) {
        let dt = min(rawDt, 0.05)
        time += dt
        scroll += Game.scrollSpeed * dt
        flash = max(0, flash - dt * 2.5)
        invulnerable = max(0, invulnerable - dt)
        movePlayer(dt, input)
        fire(dt)
        spawn(dt)
        advance(dt)
        collide()
    }

    private mutating func movePlayer(_ dt: Float, _ input: Input) {
        let dx: Float = (input.right ? 1 : 0) - (input.left ? 1 : 0)
        let dy: Float = (input.up ? 1 : 0) - (input.down ? 1 : 0)
        player.x = min(Game.playerLimitX, max(-Game.playerLimitX, player.x + dx * Game.playerSpeed * dt))
        player.y = min(Game.playerMaxY, max(Game.playerMinY, player.y + dy * Game.playerSpeed * dt))
        bank += (dx - bank) * min(1, dt * 8)
    }

    private mutating func fire(_ dt: Float) {
        shotTimer -= dt
        guard shotTimer <= 0, shots.count < Game.maxShots else { return }
        shotTimer = Game.shotInterval
        shots.append(Shot(position: player + SIMD3(0, 9, 0)))
    }

    private mutating func spawn(_ dt: Float) {
        enemyTimer -= dt
        if enemyTimer <= 0, enemies.count < Game.maxEnemies {
            enemyTimer = max(0.28, 0.9 - time * 0.006) * rand(0.6, 1.4)
            let big = rand(0, 1) < 0.15
            let palette: [SIMD4<Float>] = [SIMD4(1.0, 0.25, 0.35, 0), SIMD4(1.0, 0.55, 0.1, 0), SIMD4(0.85, 0.3, 1.0, 0)]
            let x = rand(-34, 34)
            enemies.append(Enemy(position: SIMD3(x, Game.spawnY, Game.flightHeight), speed: big ? 120 : rand(160, 250),
                                 swayPhase: rand(0, 6.28), swayWidth: big ? 5 : rand(0, 14), baseX: x,
                                 radius: big ? 9 : 5, hitPoints: big ? 6 : 1,
                                 color: big ? SIMD4(0.3, 1.0, 0.5, 0) : palette[Int(rand(0, 2.99))]))
        }
        towerTimer -= dt
        if towerTimer <= 0, towers.count < Game.maxTowers {
            towerTimer = rand(0.25, 0.6)
            let side: Float = rand(0, 1) < 0.5 ? -1 : 1
            let tall = rand(0, 1) < 0.7
            let half = tall ? SIMD3<Float>(rand(3, 5), rand(5, 12), rand(16, 38)) : SIMD3<Float>(rand(4, 9), rand(4, 9), rand(3, 9))
            let x = tall ? side * rand(44, 49) : rand(-38, 38)
            towers.append(Tower(center: SIMD3(x, Game.spawnY + 20, half.z), half: half))
        }
    }

    private mutating func advance(_ dt: Float) {
        shots = shots.map { Shot(position: $0.position + SIMD3(0, Game.shotSpeed * dt, 0)) }.filter { $0.position.y < Game.shotMaxY }
        enemies = enemies.map { e in
            var n = e
            n.position.y -= e.speed * dt
            n.swayPhase += dt * 2.2
            n.position.x = e.baseX + sin(n.swayPhase) * e.swayWidth
            n.position.z = Game.flightHeight + sin(n.swayPhase * 1.7) * 2
            return n
        }.filter { $0.position.y > Game.despawnY }
        towers = towers.map { Tower(center: $0.center - SIMD3(0, Game.scrollSpeed * dt, 0), half: $0.half) }
            .filter { $0.center.y > Game.despawnY - 20 }
        sparks = sparks.map { s in
            Spark(position: s.position + s.velocity * dt, velocity: s.velocity - SIMD3(0, 0, Game.gravity * dt), life: s.life - dt, color: s.color)
        }.filter { $0.life > 0 && $0.position.z > 0 }
    }

    private mutating func burst(at p: SIMD3<Float>, color: SIMD4<Float>, count: Int) {
        for _ in 0..<count where sparks.count < Game.maxSparks {
            let v = SIMD3<Float>(rand(-70, 70), rand(-80, 40), rand(20, 150))
            sparks.append(Spark(position: p, velocity: v, life: rand(0.5, 1.1), color: SIMD4(color.x, color.y, color.z, 1)))
        }
    }

    private mutating func collide() {
        var remainingShots: [Shot] = []
        for s in shots {
            if let i = enemies.firstIndex(where: { abs($0.position.x - s.position.x) < $0.radius + 1 && abs($0.position.y - s.position.y) < $0.radius + 3 }) {
                enemies[i].hitPoints -= 1
                if enemies[i].hitPoints <= 0 {
                    burst(at: enemies[i].position, color: enemies[i].color, count: enemies[i].radius > 6 ? 12 : 6)
                    score += enemies[i].radius > 6 ? 50 : 10
                    enemies.remove(at: i)
                } else {
                    burst(at: s.position, color: SIMD4(1, 1, 0.6, 1), count: 1)
                }
            } else {
                remainingShots.append(s)
            }
        }
        shots = remainingShots
        guard invulnerable <= 0,
              let i = enemies.firstIndex(where: { abs($0.position.x - player.x) < $0.radius + 3 && abs($0.position.y - player.y) < $0.radius + 5 }) else { return }
        burst(at: player, color: SIMD4(0.4, 0.9, 1, 1), count: 10)
        burst(at: enemies[i].position, color: enemies[i].color, count: 6)
        enemies.remove(at: i)
        flash = 1
        invulnerable = 1.5
        score = max(0, score - 30)
    }

    /// 描画用の楕円体。先頭 playerCount 個が自機、先頭 solidCount 個のうち自発光でないものが影を落とす。
    func blobs() -> (items: [Blob], solidCount: Int, playerCount: Int) {
        var out: [Blob] = []
        let blink = invulnerable > 0 && Int(time * 12) % 2 == 0
        if !blink {
            let hull = SIMD4<Float>(0.75, 0.9, 1.0, 0), wing = SIMD4<Float>(0.2, 0.6, 1.0, 0)
            let k = Game.shipScale, c = player + Game.shipLift
            let flicker = 1.6 + sin(time * 40) * 0.5
            out.append(Blob(position: c + SIMD3(0, 0, bank * 0.5) * k, radii: SIMD3(3.2, 8, 2.6) * k, color: hull))
            out.append(Blob(position: c + SIMD3(-5.5, -3, -bank * 2.5) * k, radii: SIMD3(4.5, 3, 0.9) * k, color: wing))
            out.append(Blob(position: c + SIMD3(5.5, -3, bank * 2.5) * k, radii: SIMD3(4.5, 3, 0.9) * k, color: wing))
            out.append(Blob(position: c + SIMD3(0, -9, 0) * k, radii: SIMD3(1.4, flicker * 1.6, 1.4) * k, color: SIMD4(0.3, 0.8, 1.0, 1)))
        }
        let playerCount = out.count
        out += enemies.map { Blob(position: $0.position, radii: SIMD3($0.radius, $0.radius, $0.radius * 0.6), color: $0.color) }
        let solid = out.count
        out += shots.map { Blob(position: $0.position, radii: SIMD3(0.9, 3.2, 0.9), color: SIMD4(1.0, 0.95, 0.4, 1)) }
        out += sparks.map { let r = 0.6 + $0.life * 1.4; return Blob(position: $0.position, radii: SIMD3(r, r, r), color: $0.color) }
        return (Array(out.prefix(Game.maxBlobs)), min(solid, Game.maxBlobs), playerCount)
    }

    func towerList() -> [Tower] { Array(towers.prefix(Game.maxTowers)) }
}
