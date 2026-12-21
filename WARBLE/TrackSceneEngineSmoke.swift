
import WARBLECore
import SpriteKit
import UIKit
import simd

// MARK: - Engine smoke plumes
//
// Rocket-style launch smoke, drawn on this device only from the ship
// position, heading, velocity, speed and thrust already in the snapshot.
// Nothing here touches WARBLECore, the wire or the simulation.
//
// One soft multi-lobe cloud texture is shared by a fixed ring of sprite
// nodes that stay in engineSmokeLayer for the life of the scene: no
// add/remove, no actions, one flat loop a frame, one batched draw.
extension TrackScene {
    /// Sprites in the ring; the oldest puff is recycled when it is full.
    static let engineSmokePoolSize = 250
    /// Puffs a second from one ship at the height of its ignition burst, split across its nozzles.
    static let engineSmokeBurstRate: CGFloat = 16
    /// Seconds of dense plumes after a ship lights its thrusters from low speed or after coasting.
    static let engineSmokeIgnitionSeconds: CGFloat = 5
    /// Share of the burst rate still spawned as the ignition window ends.
    static let engineSmokeIgnitionFloor: CGFloat = 0.35
    /// Speed, as a share of terminal speed, at and above which no plumes spawn at all.
    static let engineSmokeCutoffShare = 0.85
    /// A puff's life, seconds.
    static let engineSmokeLife: ClosedRange<CGFloat> = 5 ... 8
    /// Seconds after spawning before passing ships can disturb a puff.
    static let engineSmokeWakeGrace: CGFloat = 0.2
    /// How close a moving ship comes, in ship radii, to part a puff.
    static let engineSmokeWakeRadii: CGFloat = 2.5
    /// How close a thrusting ship's tail comes, in ship radii, to light a puff.
    static let engineSmokeGlowRadii: CGFloat = 4.5
    /// Warm off-white of unlit smoke.
    static let engineSmokeTint = SIMD3<Double>(0.93, 0.91, 0.86)

    struct EngineSmokePuff {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var vx: CGFloat = 0
        var vy: CGFloat = 0
        var age: CGFloat = 0
        var lifetime: CGFloat = 6
        var startScale: CGFloat = 1
        var endScale: CGFloat = 1
        var rotation: CGFloat = 0
        var angularVel: CGFloat = 0
        var baseAlpha: CGFloat = 0.5
        var ownerCar = -1
        var active = false
        /// Thruster light on this puff, 0...1, and the flame colour it takes.
        var glow: CGFloat = 0
        var glowColour = SIMD3<Double>(0.93, 0.91, 0.86)
    }

    /// Per-ship client-side launch state.
    struct EngineSmokeShip {
        var wasThrusting = false
        var ignitionLeft: CGFloat = 0
        var spawnCarry: CGFloat = 0
        var nozzleTurn = 0
    }

    /// One soft cloud: four overlapping radial lobes, each fading to zero
    /// well inside the 64x64 border, premultiplied white.
    static let engineSmokeTexture: SKTexture = {
        let size = 64
        let lobes: [(x: Double, y: Double, r: Double, w: Double)] = [
            (32, 32, 27, 1.0), (23, 27, 18, 0.8), (41, 28, 17, 0.8), (33, 42, 16, 0.7),
        ]
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for py in 0 ..< size {
            for px in 0 ..< size {
                var a = 0.0
                for lobe in lobes {
                    let dx = Double(px) + 0.5 - lobe.x
                    let dy = Double(py) + 0.5 - lobe.y
                    let t = max(0, 1 - (dx * dx + dy * dy).squareRoot() / lobe.r)
                    let soft = t * t * (3 - 2 * t)
                    a += lobe.w * soft * soft
                }
                let v = UInt8(min(1, a) * 255)
                let i = (py * size + px) * 4
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v; pixels[i + 3] = v
            }
        }
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
        let image = CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )!
        let texture = SKTexture(cgImage: image)
        texture.filteringMode = .linear
        return texture
    }()

    /// Puts the ring on its own layer between the track and the ships, so
    /// hulls and flames draw over the smoke. Cheap once it exists.
    func buildEngineSmoke() {
        if engineSmokeLayer.parent == nil {
            engineSmokeLayer.zPosition = 10
            worldLayer.addChild(engineSmokeLayer)
        }
        guard engineSmokeNodes.isEmpty else { return }
        engineSmokeNodes.reserveCapacity(Self.engineSmokePoolSize)
        for _ in 0 ..< Self.engineSmokePoolSize {
            let node = SKSpriteNode(texture: Self.engineSmokeTexture)
            node.alpha = 0
            node.colorBlendFactor = 1
            node.color = SKColor(red: CGFloat(Self.engineSmokeTint.x), green: CGFloat(Self.engineSmokeTint.y), blue: CGFloat(Self.engineSmokeTint.z), alpha: 1)
            engineSmokeLayer.addChild(node)
            engineSmokeNodes.append(node)
        }
        engineSmokePuffs = Array(repeating: EngineSmokePuff(), count: Self.engineSmokePoolSize)
        engineSmokeNext = 0
    }

    /// Hides every puff and forgets every ship's launch state: a new grid,
    /// a rebuilt track or a torn-down scene starts with clean air.
    func resetEngineSmoke() {
        for index in engineSmokePuffs.indices where engineSmokePuffs[index].active {
            engineSmokePuffs[index].active = false
            engineSmokeNodes[index].alpha = 0
        }
        engineSmokeNext = 0
        engineSmokeShips = []
    }

    private func spawnEngineSmoke(at position: CGPoint, heading: CGFloat, shipDiameter: CGFloat, owner: Int) {
        guard !engineSmokePuffs.isEmpty else { return }
        let index = engineSmokeNext
        engineSmokeNext = (engineSmokeNext + 1) % engineSmokePuffs.count
        var puff = EngineSmokePuff()
        puff.active = true
        puff.ownerCar = owner
        let back = heading + .pi
        let drift = CGFloat.random(in: -0.35 ... 0.35)
        let push = shipDiameter * CGFloat.random(in: 0.35 ... 0.7)
        puff.x = position.x + CGFloat.random(in: -0.08 ... 0.08) * shipDiameter
        puff.y = position.y + CGFloat.random(in: -0.08 ... 0.08) * shipDiameter
        puff.vx = cos(back + drift) * push
        puff.vy = sin(back + drift) * push
        puff.lifetime = CGFloat.random(in: Self.engineSmokeLife)
        // Texture is 64 px; scales are in ship diameters.
        puff.startScale = shipDiameter * CGFloat.random(in: 0.65 ... 0.85) / 64
        puff.endScale = shipDiameter * CGFloat.random(in: 3.0 ... 3.5) / 64
        puff.rotation = CGFloat.random(in: 0 ..< (2 * .pi))
        puff.angularVel = CGFloat.random(in: -0.5 ... 0.5)
        puff.baseAlpha = CGFloat.random(in: 0.45 ... 0.55)
        engineSmokePuffs[index] = puff
    }

    /// One frame of launch smoke: spawn from igniting ships, then age,
    /// drift, wake and thruster light for every live puff.
    func updateEngineSmoke(dt: Double, snapshot: TrackState) {
        buildEngineSmoke()
        engineSmokeLayer.isHidden = actorLayer.isHidden
        let step = CGFloat(max(0, min(dt, 0.1)))
        guard step > 0 else { return }
        let cars = snapshot.cars
        let count = min(cars.count, ships.count)
        if engineSmokeShips.count != count {
            engineSmokeShips = Array(repeating: EngineSmokeShip(), count: count)
        }
        let baseRadius = CGFloat(configuration.shipRadius) * pointsPerUnit * shipScale
        let terminal = max(0.2, configuration.terminalSpeed)

        // Spawning.
        for car in 0 ..< count {
            let state = cars[car]
            let thrusting = state.thrusting && !state.wrecked
            let share = state.speed / terminal
            var ship = engineSmokeShips[car]
            // Lighting the thrusters from low speed, or again after coasting
            // or lifting off the gas, starts a fresh ignition burst.
            if thrusting, !ship.wasThrusting {
                ship.ignitionLeft = Self.engineSmokeIgnitionSeconds
            }
            ship.wasThrusting = thrusting
            if thrusting, ship.ignitionLeft > 0, share < Self.engineSmokeCutoffShare {
                let window = Self.engineSmokeIgnitionFloor
                    + (1 - Self.engineSmokeIgnitionFloor) * (ship.ignitionLeft / Self.engineSmokeIgnitionSeconds)
                let speedFade = 1 - CGFloat(share / Self.engineSmokeCutoffShare)
                ship.spawnCarry += Self.engineSmokeBurstRate * window * speedFade * step
                let hullShip = ships[car]
                let diameter = 2 * baseRadius * (car == 0 ? 1.25 : 1)
                let heading = CGFloat(state.heading)
                let centre = point(state.position)
                let nozzles = hullShip.flame.children
                let scale = hullShip.bodyScale
                let look = hull(forCar: car).look
                while ship.spawnCarry >= 1 {
                    ship.spawnCarry -= 1
                    var local = CGPoint(x: CGFloat(look.nozzleY) * scale, y: 0)
                    if !nozzles.isEmpty {
                        local = nozzles[ship.nozzleTurn % nozzles.count].position
                        ship.nozzleTurn &+= 1
                    }
                    local.y += CGFloat.random(in: -0.12 ... 0.12) * diameter
                    let c = cos(heading), s = sin(heading)
                    let ax = centre.x + local.x * c - local.y * s
                    let ay = centre.y + local.x * s + local.y * c
                    let at = CGPoint(x: ax, y: ay)
                    spawnEngineSmoke(at: at, heading: heading, shipDiameter: diameter, owner: car)
                }
            } else if ship.spawnCarry > 0 {
                ship.spawnCarry = 0
            }
            ship.ignitionLeft = thrusting ? max(0, ship.ignitionLeft - step) : 0
            engineSmokeShips[car] = ship
        }

        // Gather the ships once for the wake and light checks.
        var shipX = [CGFloat](repeating: 0, count: count)
        var shipY = [CGFloat](repeating: 0, count: count)
        var shipVX = [CGFloat](repeating: 0, count: count)
        var shipVY = [CGFloat](repeating: 0, count: count)
        var shipThrust = [CGFloat](repeating: 0, count: count)
        var shipR = [CGFloat](repeating: 0, count: count)
        var shipG = [CGFloat](repeating: 0, count: count)
        var shipB = [CGFloat](repeating: 0, count: count)
        for car in 0 ..< count {
            let state = cars[car]
            let p = point(state.position)
            shipX[car] = p.x
            shipY[car] = p.y
            if !state.wrecked {
                shipVX[car] = CGFloat(state.velocity.x) * pointsPerUnit
                shipVY[car] = CGFloat(state.velocity.y) * pointsPerUnit
            }
            if state.thrusting, !state.wrecked {
                shipThrust[car] = 1
                let flame = hull(forCar: car).look.flame
                shipR[car] = CGFloat(flame.x); shipG[car] = CGFloat(flame.y); shipB[car] = CGFloat(flame.z)
            }
        }
        let wakeRadius = Self.engineSmokeWakeRadii * baseRadius
        let wakeRadiusSq = wakeRadius * wakeRadius
        let glowRadius = Self.engineSmokeGlowRadii * baseRadius
        let glowRadiusSq = glowRadius * glowRadius
        let drag = exp(-3 * step)
        let settle = exp(-4 * step)

        for index in engineSmokePuffs.indices {
            var puff = engineSmokePuffs[index]
            guard puff.active else { continue }
            puff.age += step
            let node = engineSmokeNodes[index]
            if puff.age >= puff.lifetime {
                puff.active = false
                engineSmokePuffs[index] = puff
                node.alpha = 0
                continue
            }

            var targetGlow: CGFloat = 0
            var targetColour = puff.glowColour
            if puff.age > Self.engineSmokeWakeGrace {
                for car in 0 ..< count {
                    let dx = puff.x - shipX[car]
                    let dy = puff.y - shipY[car]
                    let dSq = dx * dx + dy * dy
                    if dSq >= glowRadiusSq { continue }
                    let vx = shipVX[car], vy = shipVY[car]
                    let speed = (vx * vx + vy * vy).squareRoot()
                    let d = dSq.squareRoot()
                    // Wake: a moving ship parts the smoke to the side, drags
                    // it a little forward and spins it.
                    if dSq < wakeRadiusSq, speed > baseRadius * 0.5 {
                        let fx = vx / speed, fy = vy / speed
                        var sx = -fy, sy = fx
                        let side = dx * sx + dy * sy
                        if side < 0 { sx = -sx; sy = -sy }
                        let closeness = 1 - d / wakeRadius
                        let kick = speed * 0.6 * closeness * min(1, step * 12)
                        puff.vx += sx * kick + fx * kick * 0.25
                        puff.vy += sy * kick + fy * kick * 0.25
                        puff.angularVel += (side < 0 ? 1 : -1) * 2.5 * closeness * min(1, step * 12) * (speed / max(baseRadius, 1))
                    }
                    // Thruster light: from the tail, where the flame is.
                    if shipThrust[car] > 0 {
                        let lit = (1 - d / glowRadius) * shipThrust[car]
                        if lit > targetGlow {
                            targetGlow = lit
                            targetColour = SIMD3<Double>(shipR[car], shipG[car], shipB[car])
                        }
                    }
                }
            }
            if targetGlow >= puff.glow {
                puff.glow = targetGlow
                puff.glowColour = targetColour
            } else {
                puff.glow *= settle
                if puff.glow < 0.01 { puff.glow = 0 }
            }

            puff.vx *= drag
            puff.vy *= drag
            puff.angularVel *= drag
            puff.x += puff.vx * step
            puff.y += puff.vy * step
            puff.rotation += puff.angularVel * step

            let t = puff.age / puff.lifetime
            // Billows out fast, then keeps spreading slowly.
            let grow = 1 - (1 - t) * (1 - t) * (1 - t)
            let scale = puff.startScale + (puff.endScale - puff.startScale) * grow
            let fade = (1 - t) * (1 - t)
            let appear = min(1, puff.age / 0.12)
            node.position = CGPoint(x: puff.x, y: puff.y)
            node.setScale(scale)
            node.zRotation = puff.rotation
            node.alpha = min(1, puff.baseAlpha * fade * appear * (1 + 0.35 * puff.glow))
            let tint = Self.engineSmokeTint + (puff.glowColour - Self.engineSmokeTint) * min(1, puff.glow * 0.85)
            node.color = SKColor(red: CGFloat(tint.x), green: CGFloat(tint.y), blue: CGFloat(tint.z), alpha: 1)
            engineSmokePuffs[index] = puff
        }
    }
}
