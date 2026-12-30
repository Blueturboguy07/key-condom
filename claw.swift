// Key Condom overlay: a clear plastic condom hovers on the screen. It takes a key, rolls
// down over it, shakes it, carries it to a field and goes into the field with the key.
// (The file keeps the name "claw" from the first design.)
//
// Modes:
//   claw daemon            the overlay; takes commands from ~/.keycondom/claw/in
//   claw rect              JSON: permission, front app, mouse, focused element
//   claw fields            JSON: text fields of the front window (labels only, never values)
//   claw focus <sel>       give the focus to a field (index or part of the label)
//   claw value <sel>       write the value of a field to stdout (for keycondom only)
//   claw pastekey          press Cmd+V
//   claw trust             ask macOS for the Accessibility permission
//   claw signin <url>      Sign in with publik in a window of this app; exit 0 = done, 1 = closed
//   claw frames <dir>      draw test sheets to PNG files, no window
import AppKit
import ApplicationServices
import WebKit
#if SPARKLE
import Sparkle
#endif

// ---------------------------------------------------------------- maths

func clamp(_ v: Double, _ a: Double, _ b: Double) -> Double { min(max(v, a), b) }
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

func bezierEase(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> (Double) -> Double {
    return { x in
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<24 {
            t = (lo + hi) / 2
            let bx = 3 * (1 - t) * (1 - t) * t * x1 + 3 * (1 - t) * t * t * x2 + t * t * t
            if bx < x { lo = t } else { hi = t }
        }
        return 3 * (1 - t) * (1 - t) * t * y1 + 3 * (1 - t) * t * t * y2 + t * t * t
    }
}
let flightEase = bezierEase(0.45, 0, 0.2, 1)
let openEase = bezierEase(0.22, 1.12, 0.36, 1)

struct Spring {
    var x: Double
    var v = 0.0
    var to: Double
    let k: Double
    let c: Double
    init(_ x: Double, _ k: Double, _ c: Double) { self.x = x; self.to = x; self.k = k; self.c = c }
    mutating func step(_ dt: Double) { v += (k * (to - x) - c * v) * dt; x += v * dt }
}

struct Gesture {
    let dur: Double
    let keys: [(Double, [String: Double])]
    func value(_ u: Double, _ p: String) -> Double {
        for i in 1..<keys.count where u <= keys[i].0 {
            let a = keys[i - 1], b = keys[i]
            var k = (u - a.0) / max(b.0 - a.0, 1e-6)
            k = k * k * (3 - 2 * k)
            return lerp(a.1[p] ?? 0, b.1[p] ?? 0, k)
        }
        return 0
    }
}
let gestures: [String: Gesture] = [
    "arrive": Gesture(dur: 0.30, keys: [(0, [:]), (0.18, ["squash": 0.06]), (0.44, ["squash": -0.03]), (1, [:])]),
    "gulp": Gesture(dur: 0.62, keys: [(0, [:]), (0.15, ["scale": 0.10, "squash": 0.08]), (0.36, ["scale": -0.10, "squash": -0.06]), (0.65, ["scale": 0.03]), (1, [:])]),
    "done": Gesture(dur: 0.56, keys: [(0, [:]), (0.22, ["scale": 0.06, "squash": -0.06]), (0.48, ["squash": 0.055]), (1, [:])]),
    "wake": Gesture(dur: 0.82, keys: [(0, ["scale": -0.05]), (0.28, ["scale": 0.075, "squash": -0.07]), (0.52, ["squash": 0.035]), (1, [:])]),
]

// ---------------------------------------------------------------- look

func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
let Z: CGFloat = 1.5   // size on the screen
let SRGB = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: SRGB, colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
}

struct Step {
    var begin: () -> Double
    var tick: (Double) -> Void = { _ in }
    var end: () -> Void = {}
}

/// One character of the load. The characters are random: the overlay never gets the real key.
struct Glyph {
    let fill: CTLine, halo: CTLine, w: CGFloat
    var p = CGPoint.zero            // screen place when it is free, place in the film when it is inside
    var v = CGPoint.zero
    var rot: CGFloat = 0
    var slot = CGPoint.zero, slotRot: CGFloat = 0
    var from = CGPoint.zero, to = CGPoint.zero
    var fromScale: CGFloat = 1
    var delay = 0.0, t0 = 0.0
    var alpha: CGFloat = 1, scale: CGFloat = 1
    var free = false, landed = false
}

// ---------------------------------------------------------------- the condom

final class Sim {
    var t = 0.0
    var home: CGPoint
    var pos: CGPoint
    var prev: CGPoint
    var roll = Spring(0, 70, 13)        // 0 = rolled up, 1 = over the whole key
    var scale = Spring(1, 260, 28)
    var squash = Spring(0, 220, 10)     // rubber: it jiggles after a move
    var lean = Spring(0, 180, 24)
    var swing = Spring(0, 85, 8.5)      // the key inside moves late
    var bend = Spring(0, 60, 4.5)       // the whole film flops to the side
    var bend2 = Spring(0, 110, 6)       // and makes an S shape
    var alpha = Spring(0, 120, 21)
    var hover = Spring(1, 60, 13)
    var tilt = Spring(0, 200, 22)       // -pi/2 = it lies on its side, the open end to the right
    var stretch = Spring(0, 520, 20)    // extra length when it is pulled over a row of characters
    var evert = 0.0                     // 0 = normal, 1 = turned inside out through its own rim
    var flutter = 0.0                   // phase of the wrinkles in the film
    var act = 0.0                       // how much the film is moved at this time

    /// The load: characters cut from the source, on the way in, in the film, on the way out.
    enum Load { case none, source, swallow, gather, bag, pour }
    var load = Load.none
    var loadT = 0.0
    var glyphs: [Glyph] = []
    var landed = 0
    var jumble = 0.0
    var seed: UInt64 = 88172645463325252
    var cut: CGRect?                    // the place the characters are cut from
    var cutT = 0.0
    var cutOut: Double?
    var held = Set<String>()
    var trashT: Double?                 // the bin at the end
    var trashShut: Double?
    var spin = 0.0

    var field: CGRect?
    var fieldT = 0.0
    var fieldOut: Double?
    var fieldDone = false
    var clipY: CGFloat?
    var shakeT: Double?
    var shakeRot = 0.0, shakeX = 0.0, shakeY = 0.0
    var gesture: (Gesture, Double)?
    var pouchT: Double?                 // the foil pouch that the condom comes out of

    var steps: [Step] = []
    var stepBegun = false
    var stepStart = 0.0
    var stepDur = 0.0
    var done = false
    var onContact: (String) -> Void = { _ in }

    init(home: CGPoint) { self.home = home; pos = home; prev = home }

    var wide: Bool { pouchT != nil || trashT != nil || cut != nil || load == .source || load == .swallow || load == .gather || load == .pour || abs(stretch.x) > 0.5 }
    var busy: Bool { wide || !steps.isEmpty || gesture != nil || field != nil || act > 0.05 || abs(bend.v) > 1 }

    // ---- script pieces

    func play(_ name: String) { if let g = gestures[name] { gesture = (g, t) } }
    func appear() {
        done = false
        if alpha.to == 0 { alpha.to = 1; pos = home; prev = home; play("wake") }
    }
    func rnd() -> CGFloat {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return CGFloat(seed % 100000) / 100000
    }
    /// Place number `i` of `n` in the film: three columns, so that the characters do not hide each other.
    func cell(_ i: Int, _ n: Int) -> CGPoint {
        let rows = CGFloat((n + 2) / 3), col = CGFloat(i % 3), row = CGFloat(i / 3)
        return CGPoint(x: (col - 1) * 5.6 + (rnd() - 0.5) * 1.8, y: -16.5 + (row + 0.5) * 30 / rows + (rnd() - 0.5) * 2.4)
    }
    var demoText: [Character]? = nil    // the demo only: the characters of the fake key on the fake dashboard

    func makeGlyphs(_ count: Int) {
        let n = min(max(count, 6), 16)
        let demo = demoText
        let set = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, 6.8, nil)
        let fk = NSAttributedString.Key(kCTFontAttributeName as String)
        glyphs = (0..<n).map { i in
            var ch = i % 5 == 3 ? "-" : String(set[Int(rnd() * CGFloat(set.count)) % set.count])
            if let d = demo, i < d.count { ch = String(d[i]) }
            let fill = CTLineCreateWithAttributedString(NSAttributedString(string: ch, attributes: [
                fk: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(24, 26, 36)]))
            let halo = CTLineCreateWithAttributedString(NSAttributedString(string: ch, attributes: [
                fk: font, NSAttributedString.Key(kCTStrokeWidthAttributeName as String): 18,
                NSAttributedString.Key(kCTStrokeColorAttributeName as String): rgb(255, 255, 255)]))
            var gl = Glyph(fill: fill, halo: halo, w: CGFloat(CTLineGetTypographicBounds(fill, nil, nil, nil)))
            gl.slotRot = (rnd() - 0.5) * 1.6
            return gl
        }
        for i in 0..<n { glyphs[i].slot = cell((i * 7 + 3) % n, n) }
    }
    func showWrapped(_ count: Int) {
        if glyphs.isEmpty { makeGlyphs(count) }
        load = .bag; roll.x = 1; roll.to = 1; roll.v = 0; evert = 0
        for i in glyphs.indices { glyphs[i].p = glyphs[i].slot; glyphs[i].rot = glyphs[i].slotRot; glyphs[i].free = false; glyphs[i].alpha = 1; glyphs[i].scale = 1 }
    }
    func stopShake() { shakeT = nil; shakeRot = 0; shakeX = 0; shakeY = 0 }

    func fly(_ dest: @escaping () -> CGPoint) -> Step {
        var a = CGPoint.zero, b = CGPoint.zero, c = CGPoint.zero
        return Step(begin: { [unowned self] in
            a = self.pos; b = dest()
            let d = Double(hypot(b.x - a.x, b.y - a.y))
            c = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - CGFloat(min(d * 0.18, 90)))
            return d < 1 ? 0 : clamp(d / 900, 0.5, 1.1)
        }, tick: { [unowned self] u in
            let e = CGFloat(flightEase(u))
            let wa: CGFloat = (1 - e) * (1 - e), wc: CGFloat = 2 * (1 - e) * e, wb: CGFloat = e * e
            let x: CGFloat = wa * a.x + wc * c.x + wb * b.x
            let y: CGFloat = wa * a.y + wc * c.y + wb * b.y
            self.pos = CGPoint(x: x, y: y)
        })
    }
    func move(_ dest: CGPoint, _ dur: Double) -> Step {
        var a = CGPoint.zero
        return Step(begin: { [unowned self] in a = self.pos; return dur }, tick: { [unowned self] u in
            let e = CGFloat(flightEase(u))
            self.pos = CGPoint(x: a.x + (dest.x - a.x) * e, y: a.y + (dest.y - a.y) * e)
        })
    }
    /// A shake like a hand does it: fast, not regular, and it fades.
    func shake() -> Step {
        return Step(begin: { [unowned self] in self.shakeT = self.t; return 0.9 }, end: { [unowned self] in self.stopShake() })
    }
    func rest() -> Step { Step(begin: { [unowned self] in self.play("arrive"); return 0.3 }) }
    /// The end: a bin comes at the corner, the condom is thrown in, the lid shuts, the bin goes.
    func finish() -> [Step] {
        var go = false, a = CGPoint.zero
        return [
            Step(begin: { [unowned self] in
                go = self.held.isEmpty && self.alpha.to > 0
                guard go else { return 0 }
                self.trashT = self.t; self.trashShut = nil
                return 0.45
            }),
            Step(begin: { [unowned self] in
                guard go else { return 0 }
                a = self.pos; self.clipY = self.home.y + 115 * Z
                return 0.62
            }, tick: { [unowned self] u in
                guard go else { return }
                let b = CGPoint(x: self.home.x, y: self.home.y + 112 * Z), c = CGPoint(x: (a.x + b.x) / 2 - 26 * Z, y: a.y - 62 * Z)
                let e = CGFloat(u), wa: CGFloat = (1 - e) * (1 - e), wc: CGFloat = 2 * (1 - e) * e, wb: CGFloat = e * e
                self.pos = CGPoint(x: wa * a.x + wc * c.x + wb * b.x, y: wa * a.y + wc * c.y + wb * b.y)
                self.spin = -u * 5.2
            }, end: { [unowned self] in
                guard go else { return }
                self.alpha.x = 0; self.alpha.to = 0; self.alpha.v = 0
                self.clipY = nil; self.spin = 0; self.load = .none; self.evert = 0; self.tilt.x = 0; self.tilt.to = 0
                self.pos = self.home; self.prev = self.home
                self.trashShut = self.t
            }),
            Step(begin: { go ? 0.95 : 0 }, end: { [unowned self] in
                if go { self.trashT = nil; self.trashShut = nil }
                if self.held.isEmpty { self.done = true; self.load = .none }
            }),
        ]
    }

    // ---- commands

    /// Take the characters and wrap them. `source` is the place of the key on the screen: the
    /// characters are cut out of it. nil = they come at the condom. `count` = length of the key.
    func grab(name: String, source: CGRect?, count: Int) {
        let carrying = !held.isEmpty
        held.insert(name)
        if carrying {
            steps.append(Step(begin: { [unowned self] in self.appear(); return 0 }))
            steps.append(shake())
            return
        }
        // A new condom comes in a foil pouch. The pouch tears open and the rolled condom comes out.
        var pouch = false
        steps.append(Step(begin: { [unowned self] in
            pouch = self.alpha.to == 0
            self.load = .none; self.evert = 0; self.roll.x = 0; self.roll.to = 0; self.roll.v = 0
            guard pouch else { self.appear(); return 0 }
            self.done = false; self.pouchT = self.t; self.pos = self.home; self.prev = self.home
            return 0.98
        }))
        steps.append(Step(begin: { [unowned self] in
            guard pouch else { return 0 }
            self.alpha.x = 1; self.alpha.to = 1; self.alpha.v = 0
            return 0.32
        }, tick: { [unowned self] u in
            if pouch { self.pos = CGPoint(x: self.home.x, y: self.home.y - 52 * Z * CGFloat(flightEase(u))) }
        }))
        if let r = source {
            // The row of characters starts at the left of the field. The condom lies down on the row,
            // tip at the left, stretches to the end of the field, and snaps back with all of them.
            let left = r.minX + 8, right = r.maxX - 8
            let side = CGPoint(x: left + 34 * Z, y: r.midY)
            let up = CGPoint(x: min(max(left + 60 * Z, side.x), max(right - 20 * Z, side.x)), y: r.minY - 40 * Z)
            var a = CGPoint.zero
            steps.append(fly { CGPoint(x: side.x, y: r.minY - 44 * Z) })
            // the cut: a dashed line runs round the source, the characters come loose
            steps.append(Step(begin: { [unowned self] in
                self.makeGlyphs(count)
                let n = self.glyphs.count, row = max(min(right - left - 16, CGFloat(n) * 7.5 * Z), 40)
                for i in 0..<n {
                    self.glyphs[i].from = CGPoint(x: left + 8 + row * (CGFloat(i) + 0.5) / CGFloat(n), y: r.midY)
                    self.glyphs[i].p = self.glyphs[i].from; self.glyphs[i].scale = 0; self.glyphs[i].rot = 0; self.glyphs[i].free = false
                }
                self.load = .source; self.loadT = self.t
                self.cut = r; self.cutT = self.t; self.cutOut = nil
                return 0.55
            }))
            // sideways and down on the row
            steps.append(Step(begin: { [unowned self] in
                self.snapping = false; self.load = .swallow; self.tilt.to = -Double.pi / 2; self.roll.to = 1; a = self.pos
                return 0.36
            }, tick: { [unowned self] u in
                let e = CGFloat(flightEase(u))
                self.pos = CGPoint(x: a.x + (side.x - a.x) * e, y: a.y + (side.y - a.y) * e)
            }))
            // the stretch, almost to the size of the field
            steps.append(Step(begin: { [unowned self] in
                self.stretch.to = max(0, Double((right - side.x) / Z) - 19)
                return 0.3
            }, end: { [unowned self] in self.cutOut = self.t }))
            // the snap
            steps.append(Step(begin: { [unowned self] in self.snapping = true; self.stretch.to = 0; self.play("gulp"); return 0.36 }, end: { [unowned self] in
                self.snapping = false
                for i in self.glyphs.indices {
                    let d = CGPoint(x: self.glyphs[i].p.x - self.pos.x, y: self.glyphs[i].p.y - self.pos.y)
                    self.glyphs[i].p = CGPoint(x: min(max(-d.y / Z, -6), 6), y: min(max(d.x / Z, -17), 16))
                    self.glyphs[i].v = .zero; self.glyphs[i].free = false; self.glyphs[i].scale = 1
                }
                self.load = .bag
            }))
            // it is brought up
            steps.append(Step(begin: { [unowned self] in self.tilt.to = 0; a = self.pos; return 0.42 }, tick: { [unowned self] u in
                let e = CGFloat(flightEase(u))
                self.pos = CGPoint(x: a.x + (up.x - a.x) * e, y: a.y + (up.y - a.y) * e)
            }))
        } else {
            // no place on the screen: the characters come together at the corner
            let clump = CGPoint(x: home.x, y: home.y)
            steps.append(fly { CGPoint(x: clump.x, y: clump.y - 30 * Z) })
            steps.append(Step(begin: { [unowned self] in
                self.makeGlyphs(count)
                for i in self.glyphs.indices {
                    self.glyphs[i].p = clump; self.glyphs[i].scale = 0
                    self.glyphs[i].from = clump; self.glyphs[i].fromScale = 0
                    self.glyphs[i].to = CGPoint(x: clump.x + self.glyphs[i].slot.x * Z, y: clump.y + self.glyphs[i].slot.y * Z)
                    self.glyphs[i].delay = Double(i) * 0.022
                }
                self.load = .gather; self.loadT = self.t
                return 0.5 + Double(self.glyphs.count) * 0.022
            }))
            steps.append(move(clump, 0.2))
            steps.append(Step(begin: { [unowned self] in self.roll.to = 1; return 0.6 }, end: { [unowned self] in
                self.load = .bag
                for i in self.glyphs.indices { self.glyphs[i].p = self.glyphs[i].slot; self.glyphs[i].v = .zero }
            }))
        }
        steps.append(shake())
        steps.append(fly { [unowned self] in self.home })
        steps.append(rest())
    }

    /// Carry the load to a field. Over the field the film turns inside out through its own rim and
    /// a shake pours the characters into the field. The film stays; it flips back at home.
    /// `onContact(id)` fires when half of the characters are in the field.
    func put(id: String, rect: CGRect, count: Int) {
        let x = rect.minX + min(rect.width / 2, 28)
        let over = CGPoint(x: x, y: rect.minY - (19 + 53 + 5) * Z)
        var fired = false
        steps.append(Step(begin: { [unowned self] in
            self.appear()
            if self.load != .bag { self.showWrapped(count) }
            self.field = rect; self.fieldT = self.t; self.fieldOut = nil; self.fieldDone = false
            return 0.12
        }))
        steps.append(fly { over })
        steps.append(Step(begin: { [unowned self] in
            self.shakeT = self.t; self.load = .pour; self.loadT = self.t; self.landed = 0
            let n = self.glyphs.count, stepX = min(7 * Z, (rect.width - 20) / CGFloat(max(n, 1)))
            for i in 0..<n {
                self.glyphs[i].free = false; self.glyphs[i].landed = false
                self.glyphs[i].delay = 0.25 + Double(i) * 0.035
                self.glyphs[i].to = CGPoint(x: rect.minX + 12 + stepX * CGFloat(i), y: rect.midY)
            }
            return 1.1
        }, tick: { [unowned self] u in
            self.evert = flightEase(min(u / 0.8, 1))
            if !fired && self.landed * 2 >= self.glyphs.count { fired = true; self.onContact(id) }
        }, end: { [unowned self] in
            if !fired { self.onContact(id) }
            self.stopShake(); self.evert = 1; self.load = .none; self.fieldDone = true
        }))
        steps.append(Step(begin: { 0.45 }, end: { [unowned self] in self.fieldOut = self.t }))
        steps.append(fly { [unowned self] in self.home })
        steps.append(Step(begin: { 0.5 }, tick: { [unowned self] u in self.evert = 1 - flightEase(u) },
                          end: { [unowned self] in self.evert = 0 }))
        steps.append(Step(begin: { [unowned self] in
            if !self.held.isEmpty {
                self.showWrapped(count)
                for i in self.glyphs.indices { self.glyphs[i].scale = 0 }
            }
            return 0.3
        }))
        steps.append(contentsOf: finish())
    }

    func drop(name: String) {
        held.remove(name)
        steps.append(contentsOf: finish())
    }

    // ---- time

    func updateGlyphs(_ dt: Double) {
        let n = glyphs.count, h = CGFloat(dt)
        guard n > 0 else { return }
        switch load {
        case .none: break
        case .source:
            for i in 0..<n {
                let e = CGFloat(openEase(clamp((t - loadT - 0.1 - Double(i) * 0.014) / 0.18, 0, 1)))
                glyphs[i].scale = e
                glyphs[i].p = CGPoint(x: glyphs[i].from.x, y: glyphs[i].from.y - 5 * e)
            }
        case .swallow:
            // the open end goes over the row; when it snaps back it takes each character with it
            let rimX = max(pos.x + CGFloat(19 + stretch.x) * Z - 8 * Z, pos.x - 14 * Z)
            for i in 0..<n {
                var gl = glyphs[i]
                gl.scale += (1 - gl.scale) * min(1, h * 20)
                if snapping && gl.p.x > rimX {
                    gl.free = true
                    gl.p.x = rimX - CGFloat(i % 4) * 2.2 * Z
                    gl.p.y = gl.from.y + CGFloat(sin(Double(i) * 2.3 + t * 30)) * 2.6 * Z
                    gl.rot += h * (i % 2 == 0 ? 14 : -14)
                }
                glyphs[i] = gl
            }
        case .gather:
            for i in 0..<n {
                let u = clamp((t - loadT - glyphs[i].delay) / 0.45, 0, 1)
                let e = CGFloat(flightEase(u)), arc = CGFloat(sin(Double.pi * u))
                let a = glyphs[i].from, b = glyphs[i].to
                glyphs[i].p = CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e - arc * 12 * Z)
                glyphs[i].rot = glyphs[i].slotRot * e + arc * (i % 2 == 0 ? 1.5 : -1.5)
                glyphs[i].scale = glyphs[i].fromScale + (1 - glyphs[i].fromScale) * e
            }
        case .bag, .pour:
            // the jumble: now and then some characters get a new place; more often when the film moves
            jumble += dt * (0.12 + act * 3.2)
            if jumble > 0.1 {
                jumble = 0
                for _ in 0..<2 {
                    let a = Int(rnd() * CGFloat(n)) % n, b = Int(rnd() * CGFloat(n)) % n
                    let sa = glyphs[a].slot; glyphs[a].slot = glyphs[b].slot; glyphs[b].slot = sa      // two characters change places
                    glyphs[a].slotRot = (rnd() - 0.5) * 1.8; glyphs[b].slotRot = (rnd() - 0.5) * 1.8
                }
            }
            let tipY = -34 + CGFloat(evert) * 106      // in a flip the tip comes down and pushes the load out
            for i in 0..<n {
                var gl = glyphs[i]
                if gl.free {
                    let u = CGFloat(clamp((t - gl.t0) / 0.42, 0, 1))
                    gl.p = CGPoint(x: gl.from.x + (gl.to.x - gl.from.x) * u, y: gl.from.y + (gl.to.y - gl.from.y) * u * u)
                    gl.rot += h * (i % 2 == 0 ? 9 : -9) * (1 - u)
                    gl.rot *= 1 - min(1, h * 6 * u)
                    gl.alpha = u > 0.8 ? 1 - (u - 0.8) / 0.2 : 1
                    if u >= 1 && !gl.landed { gl.landed = true; landed += 1 }
                } else if load == .pour && t - loadT >= gl.delay {
                    gl.free = true; gl.t0 = t
                    gl.from = CGPoint(x: pos.x + gl.p.x * 0.6 * Z + CGFloat(shakeX), y: pos.y + 21 * Z)
                    gl.p = gl.from
                } else {
                    gl.v.x += ((gl.slot.x - gl.p.x) * 80 - gl.v.x * 8) * h
                    gl.v.y += ((gl.slot.y - gl.p.y) * 80 - gl.v.y * 8) * h
                    gl.p.x += gl.v.x * h; gl.p.y += gl.v.y * h
                    gl.p.y = min(max(gl.p.y, tipY + 10), 16)
                    gl.rot += (gl.slotRot - gl.rot) * min(1, h * 9)
                    gl.scale += (1 - gl.scale) * min(1, h * 14)
                }
                glyphs[i] = gl
            }
        }
    }

    func step(_ dt: Double) {
        t += dt
        while let s = steps.first {
            if !stepBegun { stepDur = s.begin(); stepStart = t; stepBegun = true }
            let u = stepDur <= 0 ? 1 : min((t - stepStart) / stepDur, 1)
            s.tick(u)
            if u < 1 { break }
            s.end(); steps.removeFirst(); stepBegun = false
        }
        if let t0 = shakeT {
            let tau = t - t0, u = clamp(tau / 0.9, 0, 1)
            let env = pow(sin(Double.pi * u), 0.8)
            let amps: [Double] = [1.0, 0.72, 1.12, 0.58, 0.95, 0.66, 0.88, 0.5, 0.8, 0.6, 0.7, 0.5]
            let phase = 2 * Double.pi * 6.4 * tau + 0.7 * sin(2 * Double.pi * 1.7 * tau)
            let amp = amps[min(Int(phase / Double.pi), amps.count - 1)]
            shakeRot = 0.34 * env * amp * sin(phase)
            shakeX = 6 * env * amp * sin(phase + 1.1)
            shakeY = 2.6 * env * sin(2 * phase + 0.4)
        }
        let vx = Double(pos.x - prev.x) / dt, vy = Double(pos.y - prev.y) / dt
        prev = pos
        let speed = hypot(vx, vy)
        lean.to = clamp(vx * 0.00035, -0.3, 0.3)
        squash.to = -min(speed * 0.00018, 0.16)
        swing.to = clamp(-vx * 0.0011, -0.5, 0.5) - shakeRot * 1.3
        bend.to = clamp(-vx * 0.022, -14, 14) - shakeRot * 34 + 1.6 * sin(t * 0.9)
        bend2.to = clamp(vx * 0.008, -6, 6) + shakeRot * 12
        hover.to = steps.isEmpty ? 1 : 0
        let want = clamp(speed / 500 + abs(shakeRot) * 3, 0, 1.5)
        act += (want - act) * min(1, dt * 7)
        flutter += dt * (0.7 + act * 7)
        roll.step(dt); scale.step(dt); squash.step(dt); lean.step(dt)
        swing.step(dt); bend.step(dt); bend2.step(dt); alpha.step(dt); hover.step(dt)
        tilt.step(dt); stretch.step(dt)
        updateGlyphs(dt)
        if let g = gesture, t - g.1 >= g.0.dur { gesture = nil }
        if let p = pouchT, t - p > 1.9 { pouchT = nil }
        if let out = fieldOut, t - out >= 0.35 { field = nil; fieldOut = nil }
        if let out = cutOut, t - out >= 0.3 { cut = nil; cutOut = nil }
    }

    var bounds: CGRect {
        if wide { return CGRect(x: -100000, y: -100000, width: 200000, height: 200000) }
        var r = CGRect(x: pos.x - 90 * Z, y: pos.y - 100 * Z, width: 180 * Z, height: 250 * Z)
        if let f = field { r = r.union(f.insetBy(dx: -30, dy: -30)) }
        return r
    }

    // ---- drawing (origin top left, y down)

    func line(_ a: CGPoint, _ b: CGPoint) -> CGPath {
        let p = CGMutablePath(); p.move(to: a); p.addLine(to: b); return p
    }

    /// One character: dark, with a white edge so that it shows on each background.
    func drawGlyph(_ g: CGContext, _ gl: Glyph, _ size: CGFloat, halo: Bool = true, fill: Bool = true) {
        guard gl.alpha > 0.01, gl.scale > 0.01 else { return }
        g.saveGState()
        g.translateBy(x: gl.p.x, y: gl.p.y); g.rotate(by: gl.rot); g.scaleBy(x: size * gl.scale, y: size * gl.scale)
        g.setAlpha(gl.alpha)
        g.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        if halo { g.textPosition = CGPoint(x: -gl.w / 2, y: 2.4); CTLineDraw(gl.halo, g) }
        if fill { g.textPosition = CGPoint(x: -gl.w / 2, y: 2.4); CTLineDraw(gl.fill, g) }
        g.restoreGState()
    }

    var snapping = false
    var thinNow: CGFloat = 1            // rubber gets thin when it is pulled long

    struct Film { var left: [CGPoint] = []; var right: [CGPoint] = []; var path = CGMutablePath() }

    /// The outline of the film, from `top` down over `len`. It is a loose bag, not a tube: it falls
    /// in round the shaft of the key, its edges have wrinkles that move, and all of it flops.
    /// `tube` = an open piece with no tip (the part that is not yet through the rim in a flip).
    func film(len: CGFloat, top: CGFloat, tube: Bool, keyed: Bool) -> Film {
        let limp: CGFloat = keyed ? 1 : 1.5
        let thin = thinNow
        let b1 = CGFloat(clamp(bend.x, -16, 16)) * limp, b2 = CGFloat(clamp(bend2.x, -8, 8)) * limp
        let sw = CGFloat(sin(clamp(swing.x, -0.22, 0.22)))
        let fl = CGFloat(flutter), loose = CGFloat(0.8 + act * 0.8)
        func ss(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
            let k = min(max((x - a) / (b - a), 0), 1); return k * k * (3 - 2 * k)
        }
        func base(_ s: CGFloat) -> CGFloat {
            if tube { return 9.4 }
            if s < 6 { return 3.4 * sqrt(min(1, (s + 0.3) / 3.2)) }
            let rd: CGFloat = keyed ? 9.9 : 8.6
            if s < 17 { let k = (s - 6) / 11; return 3.4 + (rd - 3.4) * sqrt(1 - (1 - k) * (1 - k)) }
            if !keyed { return rd }
            return rd + 1.3 * ss(22, 32, s) * ss(len, len - 8, s)      // the load makes a belly
        }
        func mid(_ s: CGFloat) -> CGFloat {
            let k = min((len - s) / 53, 1)
            var m = b1 * k * k + b2 * sin(CGFloat.pi * k) * 0.8
            if keyed && !tube { m += sw * (s - 20.5) * 0.5 * ss(14, 24, s) * ss(len, len - 3, s) }
            return m
        }
        func wrinkle(_ s: CGFloat, _ side: CGFloat) -> CGFloat {
            let slack = ss(8, 22, tube ? s + 16 : s) * ss(len, len - 5, s) * loose
            let a: CGFloat = sin(s * 0.30 + side * 1.9 + fl) * 1.15
            let b: CGFloat = sin(s * 0.62 + side * 0.7 - fl * 1.3) * 0.4
            return slack * (a + b)
        }
        var f = Film()
        var s: CGFloat = 0
        while true {
            let q = min(s, len), m = mid(q), h = base(q) * (1 + (thin - 1) * ss(6, 17, tube ? 17 : q))
            let teeth: CGFloat = 0
            f.left.append(CGPoint(x: m - h - wrinkle(q, -1), y: top + q))
            f.right.append(CGPoint(x: m + h + teeth + wrinkle(q, 1), y: top + q))
            if s >= len { break }
            s += 0.5
        }
        f.path.move(to: f.left[0])
        if tube { f.path.addLine(to: f.right[0]) }
        else { f.path.addQuadCurve(to: f.right[0], control: CGPoint(x: (f.left[0].x + f.right[0].x) / 2, y: top - 1.4)) }
        for q in f.right.dropFirst() { f.path.addLine(to: q) }
        for q in f.left.reversed() { f.path.addLine(to: q) }
        f.path.closeSubpath()
        return f
    }

    /// Thin soft plastic: a milky film, bright and dark edges, broken highlights that follow the folds.
    func drawFilm(_ g: CGContext, _ f: Film, len: CGFloat, top: CGFloat, tube: Bool, keyed: Bool) {
        let all: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        let xs = f.left.map { $0.x } + f.right.map { $0.x }
        let x0 = xs.min() ?? -10, x1 = xs.max() ?? 10

        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -6), blur: 11, color: rgb(0, 0, 0, 0.28))
        g.setFillColor(rgb(255, 242, 214, 0.24)); g.addPath(f.path); g.fillPath()
        g.restoreGState()

        g.saveGState()
        g.addPath(f.path); g.clip()
        g.drawLinearGradient(gradient([(0, rgb(255, 255, 255, 0.62)), (0.16, rgb(255, 250, 236, 0.20)),
                                       (0.5, rgb(255, 244, 220, 0.03)), (0.84, rgb(196, 168, 128, 0.20)),
                                       (1, rgb(120, 92, 58, 0.50))]),
                             start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0), options: all)
        if !tube {
            g.drawLinearGradient(gradient([(0, rgb(255, 240, 205, 0.42)), (1, rgb(255, 240, 205, 0))]),
                                 start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: top + 20), options: [])
        }
        // a path along one edge, a little inside it
        func along(_ pts: [CGPoint], _ from: CGFloat, _ to: CGFloat, _ inset: CGFloat) -> CGPath? {
            let a = Int(from * 2), b = min(Int(to * 2), pts.count - 1)
            guard b - a >= 4 else { return nil }
            let p = CGMutablePath()
            p.move(to: CGPoint(x: pts[a].x + inset, y: pts[a].y))
            for i in (a + 1)...b { p.addLine(to: CGPoint(x: pts[i].x + inset, y: pts[i].y)) }
            return p
        }
        g.setLineCap(.round); g.setLineJoin(.round)
        let o: CGFloat = tube ? 0 : 12
        g.saveGState()
        g.setShadow(offset: .zero, blur: 1.8, color: rgb(255, 255, 255, 0.85))
        g.setStrokeColor(rgb(255, 255, 255, 0.86)); g.setLineWidth(1.9)
        for (a, b) in [(o + 1, o + 13), (o + 18, min(o + 32, len - 5))] {
            if let p = along(f.left, a, b, 2.7) { g.addPath(p); g.strokePath() }
        }
        g.restoreGState()
        g.setStrokeColor(rgb(255, 255, 255, 0.32)); g.setLineWidth(1)
        if let p = along(f.right, o + 6, min(o + 20, len - 6), -2.4) { g.addPath(p); g.strokePath() }
        if !tube {
            g.setFillColor(rgb(255, 255, 255, 0.85))
            g.fillEllipse(in: CGRect(x: f.left[0].x + 0.9, y: top + 1.4, width: 1.6, height: 3))
        }
        // folds where the film falls in round the shaft
        if keyed && !tube && len > 44 {
            func fold(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint) {
                for (dy, col, w) in [(CGFloat(0), rgb(104, 80, 50, 0.26), CGFloat(0.7)), (CGFloat(0.9), rgb(255, 255, 255, 0.42), CGFloat(0.7))] {
                    let p = CGMutablePath()
                    p.move(to: CGPoint(x: a.x, y: a.y + dy))
                    p.addQuadCurve(to: CGPoint(x: b.x, y: b.y + dy), control: CGPoint(x: c.x, y: c.y + dy))
                    g.setStrokeColor(col); g.setLineWidth(w); g.addPath(p); g.strokePath()
                }
            }
            let l1 = f.left[54], r1 = f.right[62], l2 = f.left[78], r2 = f.right[50]
            fold(l1, CGPoint(x: l1.x + 5, y: l1.y + 1), CGPoint(x: l1.x + 7.5, y: l1.y + 8))
            fold(r1, CGPoint(x: r1.x - 5, y: r1.y + 2), CGPoint(x: r1.x - 8, y: r1.y + 9))
            fold(l2, CGPoint(x: l2.x + 4, y: l2.y - 1), CGPoint(x: l2.x + 6, y: l2.y - 7))
            fold(r2, CGPoint(x: r2.x - 3, y: r2.y + 1), CGPoint(x: r2.x - 4.5, y: r2.y + 6))
        }
        g.addPath(f.path); g.setStrokeColor(rgb(255, 255, 255, 0.5)); g.setLineWidth(1.6); g.strokePath()
        g.restoreGState()
        g.addPath(f.path); g.setStrokeColor(rgb(104, 80, 50, 0.42)); g.setLineWidth(0.8); g.strokePath()
    }

    /// The rolled rim: thick when the film is rolled up, thin when it is rolled out.
    func drawRim(_ g: CGContext, _ cy: CGFloat, _ rl: CGFloat) {
        let th = 4.4 - 2.3 * rl, rw: CGFloat = 12.6 * (0.35 + 0.65 * thinNow)
        let all: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        let rim = CGPath(roundedRect: CGRect(x: -rw, y: cy - th, width: rw * 2, height: th * 2),
                         cornerWidth: th, cornerHeight: th, transform: nil)
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: rgb(0, 0, 0, 0.28))
        g.setFillColor(rgb(244, 226, 190, 0.9)); g.addPath(rim); g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(rim); g.clip()
        g.drawLinearGradient(gradient([(0, rgb(255, 252, 240, 0.95)), (0.45, rgb(240, 220, 182, 0.6)), (1, rgb(150, 118, 76, 0.8))]),
                             start: CGPoint(x: 0, y: cy - th), end: CGPoint(x: 0, y: cy + th), options: all)
        g.restoreGState()
        g.addPath(rim); g.setStrokeColor(rgb(104, 80, 50, 0.5)); g.setLineWidth(0.8); g.strokePath()
        g.setLineCap(.round); g.setStrokeColor(rgb(255, 255, 255, 0.9)); g.setLineWidth(max(0.9, th * 0.38))
        g.addPath(line(CGPoint(x: -rw * 0.62, y: cy - th * 0.38), CGPoint(x: -rw * 0.12, y: cy - th * 0.38))); g.strokePath()
    }

    func drawCondom(_ g: CGContext) {
        let top: CGFloat = -34
        func contents() {
            guard load == .bag || load == .pour else { return }
            for gl in glyphs where !gl.free { drawGlyph(g, gl, 1, fill: false) }
            for gl in glyphs where !gl.free { drawGlyph(g, gl, 1, halo: false) }
        }
        if evert < 0.01 {
            let extra = CGFloat(max(stretch.x, -12))
            thinNow = max(0.5, 1 / sqrt(1 + max(extra, 0) / 53))
            let rl = CGFloat(clamp(roll.x, 0, 1.04)), len = 17 + 36 * rl + extra * rl
            let keyed = load == .bag || load == .gather
            contents()
            drawFilm(g, film(len: len, top: top, tube: false, keyed: keyed), len: len, top: top, tube: false, keyed: keyed)
            drawRim(g, top + len, rl)
            thinNow = 1
            return
        }
        // The flip. The tip goes down through the rim. `high` is the film that is still above the rim;
        // the part that went through is the same shape upside down, from the fold to the tip.
        let full: CGFloat = 53, rimY = top + full
        let through = CGFloat(evert) * 2 * full, high = full - through / 2, inner = through / 2
        g.saveGState()
        g.translateBy(x: 0, y: rimY - high); g.scaleBy(x: 0.87, y: -1)
        drawFilm(g, film(len: inner, top: -inner, tube: false, keyed: false), len: inner, top: -inner, tube: false, keyed: false)
        g.restoreGState()
        contents()
        if high > 1.5 {
            drawFilm(g, film(len: high, top: rimY - high, tube: true, keyed: false), len: high, top: rimY - high, tube: true, keyed: false)
            let lip = CGPath(roundedRect: CGRect(x: -9.9, y: rimY - high - 1.3, width: 19.8, height: 2.6), cornerWidth: 1.3, cornerHeight: 1.3, transform: nil)
            g.setFillColor(rgb(250, 238, 212, 0.85)); g.addPath(lip); g.fillPath()
            g.setStrokeColor(rgb(104, 80, 50, 0.4)); g.setLineWidth(0.7); g.addPath(lip); g.strokePath()
        }
        drawRim(g, rimY, 1)
    }

    /// The cut: a dashed line runs round the source like a pair of scissors goes round it.
    func drawCut(_ g: CGContext) {
        guard let r = cut else { return }
        let box = r.insetBy(dx: -4, dy: -4)
        let fade = cutOut.map { 1 - clamp((t - $0) / 0.3, 0, 1) } ?? 1
        let total = 2 * (box.width + box.height)
        var left = total * CGFloat(flightEase(clamp((t - cutT) / 0.42, 0, 1)))
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                       CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY)]
        let path = CGMutablePath()
        path.move(to: corners[0])
        var head = corners[0], dir = CGPoint(x: 1, y: 0)
        for i in 1..<corners.count where left > 0 {
            let a = corners[i - 1], b = corners[i], d = hypot(b.x - a.x, b.y - a.y), k = min(left / d, 1)
            head = CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
            dir = CGPoint(x: (b.x - a.x) / d, y: (b.y - a.y) / d)
            path.addLine(to: head); left -= d
        }
        g.saveGState()
        g.setLineCap(.butt); g.setLineDash(phase: 0, lengths: [5, 3.5])
        g.setStrokeColor(rgb(20, 22, 30, 0.6 * fade)); g.setLineWidth(3); g.addPath(path); g.strokePath()
        g.setStrokeColor(rgb(255, 255, 255, fade)); g.setLineWidth(1.5); g.addPath(path); g.strokePath()
        g.restoreGState()
        // the scissors at the head of the cut: two blades that open and shut
        if t - cutT < 0.42 {
            let snip = CGFloat(0.42 * abs(sin(t * 34)))
            g.saveGState()
            g.translateBy(x: head.x, y: head.y); g.rotate(by: atan2(dir.y, dir.x))
            g.setLineCap(.round)
            for sgn in [CGFloat(-1), 1] {
                g.saveGState(); g.rotate(by: sgn * snip)
                for (wd, col) in [(CGFloat(4.4), rgb(20, 22, 30, 0.7)), (CGFloat(2.4), rgb(236, 240, 246))] {
                    g.setStrokeColor(col); g.setLineWidth(wd)
                    g.move(to: CGPoint(x: -9, y: 0)); g.addLine(to: CGPoint(x: 9, y: 0)); g.strokePath()
                }
                g.setFillColor(rgb(20, 22, 30, 0.7)); g.fillEllipse(in: CGRect(x: -16.5, y: sgn * 3.5 - 4.5, width: 9, height: 9))
                g.setFillColor(rgb(226, 60, 76)); g.fillEllipse(in: CGRect(x: -15.5, y: sgn * 3.5 - 3.5, width: 7, height: 7))
                g.setBlendMode(.clear); g.fillEllipse(in: CGRect(x: -13.5, y: sgn * 3.5 - 1.5, width: 3, height: 3)); g.setBlendMode(.normal)
                g.restoreGState()
            }
            g.restoreGState()
        }
    }

    /// The bin: a metal can with ribs and a lid on a hinge. `front` = the part that hides what is in it.
    func drawTrash(_ g: CGContext, front: Bool) {
        guard let t0 = trashT else { return }
        let tau = t - t0
        let grow = CGFloat(openEase(clamp(tau / 0.25, 0, 1)))
        var lid = CGFloat(1.25 * flightEase(clamp((tau - 0.12) / 0.3, 0, 1)))
        var bounce: CGFloat = 0, fade: CGFloat = 1
        if let s0 = trashShut {
            let a = t - s0
            lid = 1.25 * CGFloat(1 - clamp(a / 0.13, 0, 1))
            if a > 0.13 { bounce = CGFloat(0.09 * exp(-9 * (a - 0.13)) * cos(34 * (a - 0.13))) }
            fade = CGFloat(1 - clamp((a - 0.6) / 0.3, 0, 1))
        }
        let all: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        g.saveGState()
        g.translateBy(x: home.x, y: home.y + 122 * Z)       // the bottom of the bin
        g.scaleBy(x: Z * grow * (1 + bounce), y: Z * grow * (1 - bounce))
        g.setAlpha(fade)
        if !front {
            // the dark hole
            g.setFillColor(rgb(16, 18, 24, 0.95)); g.fillEllipse(in: CGRect(x: -16.5, y: -46, width: 33, height: 7))
            g.restoreGState(); return
        }
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        let body = CGMutablePath()
        body.move(to: CGPoint(x: -17, y: -42)); body.addLine(to: CGPoint(x: 17, y: -42))
        body.addLine(to: CGPoint(x: 13.5, y: -2)); body.addQuadCurve(to: CGPoint(x: -13.5, y: -2), control: CGPoint(x: 0, y: 2))
        body.closeSubpath()
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -5), blur: 9, color: rgb(0, 0, 0, 0.35))
        g.setFillColor(rgb(150, 160, 178)); g.addPath(body); g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(body); g.clip()
        g.drawLinearGradient(gradient([(0, rgb(132, 142, 162)), (0.2, rgb(228, 233, 242)), (0.42, rgb(170, 179, 198)),
                                       (0.8, rgb(112, 122, 144)), (1, rgb(78, 86, 106))]),
                             start: CGPoint(x: -17, y: 0), end: CGPoint(x: 17, y: 0), options: all)
        for i in -2...2 {
            let xt = CGFloat(i) * 6.2, xb = CGFloat(i) * 4.9
            g.setStrokeColor(rgb(60, 68, 88, 0.45)); g.setLineWidth(0.9)
            g.move(to: CGPoint(x: xt, y: -38)); g.addLine(to: CGPoint(x: xb, y: -4)); g.strokePath()
            g.setStrokeColor(rgb(255, 255, 255, 0.5)); g.setLineWidth(0.7)
            g.move(to: CGPoint(x: xt - 1, y: -38)); g.addLine(to: CGPoint(x: xb - 1, y: -4)); g.strokePath()
        }
        g.restoreGState()
        g.addPath(body); g.setStrokeColor(rgb(52, 58, 76, 0.75)); g.setLineWidth(0.8); g.strokePath()
        func band(_ r: CGRect, _ rad: CGFloat) {
            let p = CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
            g.saveGState(); g.addPath(p); g.clip()
            g.drawLinearGradient(gradient([(0, rgb(240, 244, 250)), (0.5, rgb(170, 179, 198)), (1, rgb(96, 106, 128))]),
                                 start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: all)
            g.restoreGState()
            g.addPath(p); g.setStrokeColor(rgb(52, 58, 76, 0.75)); g.setLineWidth(0.8); g.strokePath()
        }
        band(CGRect(x: -18.5, y: -45, width: 37, height: 4.6), 2.3)
        // the lid turns on a hinge at the right
        g.saveGState()
        g.translateBy(x: 18.5, y: -45); g.rotate(by: lid); g.translateBy(x: -18.5, y: 45)
        band(CGRect(x: -4.5, y: -53.5, width: 9, height: 4), 2)
        band(CGRect(x: -19.5, y: -50.5, width: 39, height: 5.6), 2.8)
        g.restoreGState()
        g.endTransparencyLayer()
        g.restoreGState()
    }

    func draw(_ g: CGContext) {
        // the field lights up
        if let r = field {
            let fadeIn = clamp((t - fieldT) / 0.2, 0, 1)
            let fadeOut = fieldOut.map { 1 - clamp((t - $0) / 0.35, 0, 1) } ?? 1
            let a = fadeIn * fadeOut
            let c: (Double, Double, Double) = fieldDone ? (84, 214, 140) : (255, 214, 120)
            let box = r.insetBy(dx: -3, dy: -3), rad = min(9, box.height / 2)
            let path = CGPath(roundedRect: box, cornerWidth: rad, cornerHeight: rad, transform: nil)
            g.saveGState()
            g.setShadow(offset: .zero, blur: 10, color: rgb(c.0, c.1, c.2, 0.95 * a))
            g.setStrokeColor(rgb(c.0, c.1, c.2, 0.95 * a)); g.setLineWidth(2); g.addPath(path); g.strokePath()
            g.restoreGState()
            g.setStrokeColor(rgb(255, 255, 255, 0.55 * a)); g.setLineWidth(0.8); g.addPath(path); g.strokePath()
        }
        drawCut(g)
        drawTrash(g, front: false)
        // characters that are not in the film
        if load == .source || load == .swallow || load == .gather { for gl in glyphs { drawGlyph(g, gl, Z * 1.2) } }
        if load == .pour { for gl in glyphs where gl.free { drawGlyph(g, gl, Z * 1.2) } }
        // the condom, with the characters in it
        let shown = CGFloat(clamp(alpha.x, 0, 1))
        if shown > 0.01 {
            var gs = 0.0, gq = 0.0
            if let ge = gesture {
                let u = (t - ge.1) / ge.0.dur
                gs = ge.0.value(u, "scale"); gq = ge.0.value(u, "squash")
            }
            let s = Z * CGFloat((scale.x + gs) * (1 + 0.012 * sin(t * 1.5)) * (0.86 + 0.14 * Double(shown)))
            let q = CGFloat(clamp(squash.x + gq, -0.25, 0.25))
            g.saveGState()
            if let cy = clipY { g.clip(to: CGRect(x: -100000, y: -100000, width: 200000, height: cy + 100000)) }
            g.translateBy(x: pos.x + CGFloat(shakeX), y: pos.y + CGFloat(shakeY + sin(t * 1.35) * 2.6 * hover.x))
            g.rotate(by: CGFloat(lean.x + shakeRot + spin + tilt.x))
            g.scaleBy(x: s * (1 + q), y: s * (1 - q))
            g.setAlpha(shown); g.beginTransparencyLayer(auxiliaryInfo: nil)
            drawCondom(g)
            g.endTransparencyLayer()
            g.restoreGState()
        }
        drawPouch(g)
        drawTrash(g, front: true)
    }

    /// The whole pouch, 46 x 46 with its middle at the origin: red foil, crimped ends, seal lines.
    func pouchArt(_ g: CGContext) {
        let w: CGFloat = 23, n = 12, st = 2 * w / CGFloat(n)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -w, y: -w))
        for i in 0..<n { let x = -w + CGFloat(i) * st; p.addLine(to: CGPoint(x: x + st / 2, y: -w - 2.2)); p.addLine(to: CGPoint(x: x + st, y: -w)) }
        p.addLine(to: CGPoint(x: w, y: w))
        for i in 0..<n { let x = w - CGFloat(i) * st; p.addLine(to: CGPoint(x: x - st / 2, y: w + 2.2)); p.addLine(to: CGPoint(x: x - st, y: w)) }
        p.closeSubpath()
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -5), blur: 9, color: rgb(0, 0, 0, 0.32))
        g.setFillColor(rgb(190, 30, 48)); g.addPath(p); g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(p); g.clip()
        g.drawLinearGradient(gradient([(0, rgb(226, 52, 70)), (0.25, rgb(150, 18, 36)), (0.45, rgb(240, 92, 104)),
                                       (0.6, rgb(168, 24, 44)), (0.8, rgb(220, 50, 68)), (1, rgb(122, 12, 30))]),
                             start: CGPoint(x: -w, y: -w), end: CGPoint(x: w, y: w), options: [])
        // crimp lines on the two sealed ends
        g.setStrokeColor(rgb(84, 6, 18, 0.34)); g.setLineWidth(0.5)
        var x = -w + 1
        while x < w { for y in [-w, w - 5] { g.addPath(line(CGPoint(x: x, y: y), CGPoint(x: x, y: y + 5))) }; x += 2 }
        g.strokePath()
        // seal lines: a dark line and a light line
        for (dx, col) in [(CGFloat(0.5), rgb(90, 8, 22, 0.5)), (CGFloat(-0.5), rgb(255, 176, 184, 0.6))] {
            g.setStrokeColor(col); g.setLineWidth(0.7)
            g.addPath(line(CGPoint(x: -w, y: -w + 5 + dx), CGPoint(x: w, y: -w + 5 + dx)))
            g.addPath(line(CGPoint(x: -w, y: w - 5 + dx), CGPoint(x: w, y: w - 5 + dx)))
            g.strokePath()
        }
        // one hard strip of light across the foil
        let shine = CGMutablePath()
        shine.move(to: CGPoint(x: -w, y: 6)); shine.addLine(to: CGPoint(x: 4, y: -w - 3)); shine.addLine(to: CGPoint(x: 12, y: -w - 3)); shine.addLine(to: CGPoint(x: -w, y: 15))
        shine.closeSubpath()
        g.setFillColor(rgb(255, 255, 255, 0.26)); g.addPath(shine); g.fillPath()
        g.restoreGState()
        g.addPath(p); g.setStrokeColor(rgb(78, 6, 18, 0.7)); g.setLineWidth(0.8); g.strokePath()
    }

    /// The pouch comes. A tear runs across it on a slant, from the left edge up to the right. The part
    /// that is already free folds toward the viewer. At the end the strip snaps off: three short
    /// lines mark the snap. Then the condom comes out and the pouch falls.
    func drawPouch(_ g: CGContext) {
        guard let t0 = pouchT else { return }
        let tau = t - t0, w: CGFloat = 23
        let grow = CGFloat(openEase(clamp(tau / 0.22, 0, 1)))
        let ripU = clamp((tau - 0.3) / 0.55, 0, 1)
        let rip = CGFloat(ripU * ripU * (0.4 + 0.6 * ripU))        // slow start, fast end, like a real tear
        let away = CGFloat(max(0, tau - 0.85)), fall = CGFloat(max(0, tau - 1.3))
        let a = CGPoint(x: -w - 1, y: -4), b = CGPoint(x: w + 1, y: -17)
        let jag: [CGFloat] = [0, -1.0, 0.7, -0.6, 1.1, -0.5, 0.8, -1.1, 0.4, -0.8, 1.0, -0.4, 0]
        let tear = (0...12).map { i -> CGPoint in
            let k = CGFloat(i) / 12
            return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k + jag[i])
        }
        let front = CGPoint(x: a.x + (b.x - a.x) * rip, y: a.y + (b.y - a.y) * rip)
        let slant = atan2(b.y - a.y, b.x - a.x)
        // one piece of the pouch: above or below the tear, between x0 and x1
        func piece(top: Bool, _ x0: CGFloat, _ x1: CGFloat, lit: CGFloat = 0, edgeTo: CGFloat) {
            guard x1 - x0 > 0.2 else { return }
            let c = CGMutablePath()
            c.move(to: tear[0])
            for q in tear.dropFirst() { c.addLine(to: q) }
            c.addLine(to: CGPoint(x: w + 3, y: top ? -40 : 40)); c.addLine(to: CGPoint(x: -w - 3, y: top ? -40 : 40))
            c.closeSubpath()
            g.saveGState()
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            g.clip(to: CGRect(x: x0, y: -60, width: x1 - x0, height: 120))
            g.addPath(c); g.clip()
            pouchArt(g)
            if lit > 0 {
                g.setBlendMode(.sourceAtop)
                g.setFillColor(rgb(255, 255, 255, Double(lit))); g.fill(CGRect(x: -40, y: -40, width: 80, height: 80))
                g.setBlendMode(.normal)
            }
            g.clip(to: CGRect(x: -60, y: -60, width: 60 + edgeTo, height: 120))
            // the foil is silver inside: a thin light line shows on the torn edge
            g.setStrokeColor(rgb(246, 238, 238, 0.95)); g.setLineWidth(1.1); g.setLineJoin(.round)
            g.move(to: tear[0]); for q in tear.dropFirst() { g.addLine(to: q) }
            g.strokePath()
            g.endTransparencyLayer()
            g.restoreGState()
        }
        g.saveGState()
        g.translateBy(x: home.x, y: home.y); g.scaleBy(x: Z * grow, y: Z * grow)
        let tug = rip > 0 && rip < 1 ? CGFloat(sin(tau * 52)) * 0.035 * rip : 0
        let kick = away > 0 ? 0.13 * exp(-9 * away) * sin(38 * away) : 0
        // the body of the pouch
        if fall < 0.5 {
            g.saveGState()
            g.translateBy(x: -30 * fall, y: 330 * fall * fall); g.rotate(by: -1.1 * fall + tug + kick)
            g.setAlpha(1 - fall / 0.5)
            piece(top: false, -40, 40, edgeTo: away > 0 ? 40 : front.x)
            g.restoreGState()
        }
        if away <= 0 {
            // the strip: the part right of the tear front is still on the pouch
            g.saveGState(); g.rotate(by: tug)
            piece(top: true, front.x, 40, edgeTo: -60)
            g.restoreGState()
        }
        if away < 0.38 && rip > 0 {
            // the free part folds toward the viewer: shorter along the tear, larger, it hangs down in front
            let fore = 1 - 0.5 * rip, droop = -0.55 * rip, near = 1 + 0.10 * rip + 1.3 * away
            g.saveGState()
            g.setAlpha(1 - away / 0.38)
            g.translateBy(x: front.x - 26 * away, y: front.y + 30 * away + 260 * away * away)
            g.rotate(by: droop - 3.2 * away + tug)
            g.scaleBy(x: near, y: near)
            g.rotate(by: slant); g.scaleBy(x: fore, y: 1); g.rotate(by: -slant)
            g.translateBy(x: -front.x, y: -front.y)
            g.setShadow(offset: CGSize(width: 2, height: -5), blur: 7, color: rgb(0, 0, 0, 0.4))
            piece(top: true, -40, away > 0 ? 40 : front.x, lit: 0.16 * rip, edgeTo: 40)
            g.restoreGState()
        }
        // the snap: three short lines at the place where the last piece lets go
        if away > 0 && away < 0.22 {
            let u = away / 0.22
            g.setLineCap(.round)
            for (wd, col) in [(CGFloat(3), rgb(30, 31, 36, 0.55 * Double(1 - u))), (CGFloat(1.6), rgb(255, 255, 255, Double(1 - u)))] {
                g.setStrokeColor(col); g.setLineWidth(wd)
                for i in -1...1 {
                    let ang = slant + CGFloat(i) * 0.6, r0 = 4 + 7 * u
                    g.move(to: CGPoint(x: b.x + cos(ang) * r0, y: b.y + sin(ang) * r0))
                    g.addLine(to: CGPoint(x: b.x + cos(ang) * (r0 + 7), y: b.y + sin(ang) * (r0 + 7)))
                }
                g.strokePath()
            }
        }
        g.restoreGState()
    }
}

// ---------------------------------------------------------------- accessibility

let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

func axAttr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func axStr(_ e: AXUIElement, _ name: String) -> String? {
    guard let s = axAttr(e, name) as? String else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
}
func axElem(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    guard let v = axAttr(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}
func axFrame(_ e: AXUIElement) -> CGRect? {
    guard let p = axAttr(e, "AXPosition"), let s = axAttr(e, "AXSize") else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt)
    AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}
func axLabel(_ e: AXUIElement) -> String {
    var parts: [String] = []
    for name in ["AXTitle", "AXDescription", "AXPlaceholderValue"] { if let s = axStr(e, name) { parts.append(s) } }
    if let t = axElem(e, "AXTitleUIElement"), let s = axStr(t, "AXValue") ?? axStr(t, "AXTitle") { parts.append(s) }
    if parts.isEmpty, let s = axStr(e, "AXHelp") ?? axStr(e, "AXDOMIdentifier") { parts.append(s) }
    var seen = Set<String>()
    return parts.filter { seen.insert($0).inserted }.joined(separator: " / ")
}
func frontApp() -> (NSRunningApplication, AXUIElement)? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let e = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(e, 1.5)
    return (app, e)
}
/// Chrome and Electron build their web accessibility tree only on request.
func wakeWebTree(_ app: AXUIElement) {
    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    usleep(400_000)
}
func isEditable(_ e: AXUIElement) -> Bool {
    guard let role = axStr(e, "AXRole") else { return false }
    return editableRoles.contains(role)
}
/// The part of a frame that is on a screen and in its window. A window can hang off the screen.
func visiblePart(_ f: CGRect, of e: AXUIElement) -> CGRect {
    var r = f
    if let w = axElem(e, "AXWindow").flatMap(axFrame) { r = r.intersection(w) }
    if let main = NSScreen.screens.first {
        var all = CGRect.null
        for s in NSScreen.screens {
            all = all.union(CGRect(x: s.frame.minX, y: main.frame.height - s.frame.maxY, width: s.frame.width, height: s.frame.height))
        }
        r = r.intersection(all)
    }
    return r.isNull || r.width < 8 || r.height < 4 ? f : r
}
func describe(_ e: AXUIElement) -> [String: Any]? {
    guard let raw = axFrame(e), raw.width > 1, raw.height > 1 else { return nil }
    let f = visiblePart(raw, of: e)
    return ["x": f.minX, "y": f.minY, "w": f.width, "h": f.height,
            "role": axStr(e, "AXRole") ?? "", "subrole": axStr(e, "AXSubrole") ?? "",
            "label": axLabel(e), "editable": isEditable(e)]
}
func focusedElement(_ app: AXUIElement) -> AXUIElement? {
    var e = axElem(app, "AXFocusedUIElement")
    if e == nil || !isEditable(e!) {
        wakeWebTree(app)
        e = axElem(app, "AXFocusedUIElement") ?? e
    }
    return e
}
func findFields(_ app: AXUIElement) -> [(AXUIElement, [String: Any])] {
    var webAreas = 0, webLive = 0
    func walk() -> [(AXUIElement, [String: Any])] {
        var out: [(AXUIElement, [String: Any])] = []
        var queue: [AXUIElement] = [axElem(app, "AXFocusedWindow") ?? app]
        var seen = 0
        webAreas = 0; webLive = 0
        let stop = Date().addingTimeInterval(3)
        while !queue.isEmpty, seen < 8000, Date() < stop {
            let e = queue.removeFirst(); seen += 1
            if isEditable(e), let d = describe(e) { out.append((e, d)); continue }
            let kids = axAttr(e, "AXChildren") as? [AXUIElement] ?? []
            if axStr(e, "AXRole") == "AXWebArea" { webAreas += 1; if !kids.isEmpty { webLive += 1 } }
            queue.append(contentsOf: kids)
        }
        return out
    }
    var found = walk()
    // A browser or an Electron app gives its page to the Accessibility API only after a request, and then
    // it builds the page tree in the background. The address bar is there before the page fields are.
    var pid: pid_t = 0
    AXUIElementGetPid(app, &pid)
    let mark = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".keycondom/woke-\(pid)")
    let woke = FileManager.default.fileExists(atPath: mark.path)
    if webLive == 0 && (!woke || webAreas > 0 || found.isEmpty) {
        wakeWebTree(app)
        found = walk()
        var tries = 0
        // first time for this app: wait for a page tree for 4 s at most; later only if an empty page is in view
        while webLive == 0 && (webAreas > 0 || !woke) && tries < 11 { usleep(350_000); found = walk(); tries += 1 }
        if ProcessInfo.processInfo.environment["KEYCONDOM_DEBUG"] != nil {
            FileHandle.standardError.write("claw: web areas \(webAreas), with content \(webLive), tries \(tries), fields \(found.count)\n".data(using: .utf8)!)
        }
        if webLive > 0 { usleep(300_000); found = walk() }       // the tree can still grow for a moment
        try? FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: mark.path, contents: nil)
    }
    found.sort { a, b in
        let ay = a.1["y"] as! CGFloat, by = b.1["y"] as! CGFloat
        return abs(ay - by) > 4 ? ay < by : (a.1["x"] as! CGFloat) < (b.1["x"] as! CGFloat)
    }
    return found
}
func pick(_ fields: [(AXUIElement, [String: Any])], _ sel: String) -> (AXUIElement, [String: Any])? {
    if let i = Int(sel) { return i >= 1 && i <= fields.count ? fields[i - 1] : nil }
    let want = sel.lowercased()
    let labels = fields.map { ($0.1["label"] as! String).lowercased() }
    if let i = labels.firstIndex(of: want) { return fields[i] }
    if let i = labels.firstIndex(where: { $0.contains(want) }) { return fields[i] }
    return nil
}
func emit(_ obj: Any) {
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    FileHandle.standardOutput.write(data); print("")
}
func mouseTopLeft() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

func cmdRect() {
    var out: [String: Any] = ["trusted": AXIsProcessTrusted()]
    let m = mouseTopLeft()
    out["mouse"] = ["x": m.x, "y": m.y]
    if let (app, e) = frontApp() {
        out["front"] = ["pid": Int(app.processIdentifier), "bundle": app.bundleIdentifier ?? "", "name": app.localizedName ?? ""]
        if AXIsProcessTrusted(), let f = focusedElement(e), let d = describe(f) { out["focus"] = d }
    }
    emit(out)
}
func cmdFields() {
    guard AXIsProcessTrusted(), let (_, e) = frontApp() else { emit(["trusted": AXIsProcessTrusted(), "fields": []]); return }
    emit(["trusted": true, "fields": findFields(e).map { $0.1 }])
}
func cmdFocus(_ sel: String) {
    guard AXIsProcessTrusted(), let (_, app) = frontApp() else { emit(["ok": false, "error": "no permission"]); return }
    guard let (e, d) = pick(findFields(app), sel), let f = axFrame(e) else { emit(["ok": false, "error": "no field matches"]); return }
    var method = "ax"
    AXUIElementSetAttributeValue(e, "AXFocused" as CFString, kCFBooleanTrue)
    usleep(150_000)
    let now = axElem(app, "AXFocusedUIElement").flatMap(axFrame)
    if now == nil || !now!.intersects(f) || now!.width > f.width * 1.5 + 8 {
        method = "click"
        let back = mouseTopLeft(), c = CGPoint(x: f.midX, y: f.midY)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: c, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(40_000)
        }
        usleep(120_000)
        CGWarpMouseCursorPosition(back)
    }
    var out = d; out["ok"] = true; out["method"] = method
    emit(out)
}
func cmdValue(_ sel: String) {
    guard AXIsProcessTrusted(), let (_, app) = frontApp() else { exit(2) }
    let e: AXUIElement? = sel == "focused" ? focusedElement(app) : pick(findFields(app), sel)?.0
    guard let el = e, let v = axAttr(el, "AXValue") as? String else { exit(3) }
    FileHandle.standardOutput.write(v.data(using: .utf8)!)
}
func cmdPasteKey() {
    guard AXIsProcessTrusted() else { exit(2) }
    let src = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
        let ev = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down)   // 9 = V
        ev?.flags = .maskCommand
        ev?.post(tap: .cghidEventTap)
        usleep(20_000)
    }
}

// ---------------------------------------------------------------- the overlay

final class ClawView: NSView {
    var sim: Sim!
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        sim.draw(g)
    }
}

func runDaemon() {
    let spool = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYCONDOM_HOME"] ?? NSHomeDirectory() + "/.keycondom").appendingPathComponent("claw")
    let inDir = spool.appendingPathComponent("in"), outDir = spool.appendingPathComponent("out")
    let fm = FileManager.default
    try? fm.createDirectory(at: inDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
    let pidFile = spool.appendingPathComponent("pid")
    if let old = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(old.trimmingCharacters(in: .whitespacesAndNewlines)),
       pid != getpid(), kill(pid, 0) == 0 { exit(0) }
    try? "\(getpid())".write(to: pidFile, atomically: true, encoding: .utf8)

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let screens = NSScreen.screens
    guard let main = screens.first else { exit(1) }
    let union = screens.reduce(main.frame) { $0.union($1.frame) }
    // Accessibility space: origin at the top left of the main screen, y down.
    let origin = CGPoint(x: union.minX, y: main.frame.height - union.maxY)
    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }

    let window = NSWindow(contentRect: union, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    let view = ClawView(frame: NSRect(origin: .zero, size: union.size))
    let sim = Sim(home: toView(CGPoint(x: main.frame.width - 110, y: 130)))
    view.sim = sim
    sim.seed = UInt64(Date().timeIntervalSince1970 * 1000) | 1
    sim.onContact = { id in fm.createFile(atPath: outDir.appendingPathComponent(id).path, contents: nil) }
    window.contentView = view
    window.orderFrontRegardless()

    func poll() {
        guard let names = try? fm.contentsOfDirectory(atPath: inDir.path) else { return }
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = inDir.appendingPathComponent(name)
            defer { try? fm.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url),
                  let c = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let op = c["op"] as? String else { continue }
            let key = c["name"] as? String ?? "key"
            func num(_ k: String) -> CGFloat? { (c[k] as? NSNumber).map { CGFloat(truncating: $0) } }
            switch op {
            case "grab":
                var at: CGRect?
                if let x = num("x"), let y = num("y") {
                    let o = toView(CGPoint(x: x, y: y))
                    at = CGRect(x: o.x, y: o.y, width: num("w") ?? 28, height: num("h") ?? 28)
                }
                sim.demoText = key == "demo" ? (c["demo"] as? String).map { Array($0) } : nil
                sim.grab(name: key, source: at, count: (c["len"] as? NSNumber)?.intValue ?? 20)
            case "put":
                guard let x = num("x"), let y = num("y") else { continue }
                let o = toView(CGPoint(x: x, y: y))
                sim.held.insert(key)
                sim.put(id: c["id"] as? String ?? "0", rect: CGRect(x: o.x, y: o.y, width: num("w") ?? 0, height: num("h") ?? 0), count: (c["len"] as? NSNumber)?.intValue ?? 20)
            case "drop": sim.drop(name: key)
            case "quit": exit(0)
            default: break
            }
        }
    }

    var last = CACurrentMediaTime(), lastBounds = sim.bounds, tick = 0
    let started = last
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
        tick += 1
        if tick % 3 == 0 { poll() }
        if !sim.busy && tick % 2 == 1 { return }   // 30 Hz at rest
        let now = CACurrentMediaTime()
        var dt = min(now - last, 0.05); last = now
        while dt > 1e-6 { let h = min(dt, 1.0 / 120); sim.step(h); dt -= h }
        let b = sim.bounds
        view.setNeedsDisplay(b.union(lastBounds).intersection(view.bounds))
        lastBounds = b
        if (sim.done && sim.steps.isEmpty) || now - started > 3 * 3600 {
            try? fm.removeItem(at: pidFile)
            exit(0)
        }
    }
    RunLoop.main.add(timer, forMode: .common)
    app.run()
}

// ---------------------------------------------------------------- Sign in with publik

/// The publik sign-in page in a window of this app. No browser opens. The session is in memory only.
final class SignIn: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate, NSToolbarDelegate {
    var done = false
    weak var main: WKWebView?
    var popups: [(NSWindow, WKWebView)] = []
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === main && webView.url?.path.hasPrefix("/embed/done") == true && !done {
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { print("done"); exit(0) }
        }
    }
    // The Google and GitHub buttons open a small window (/signin-popup). It is a window of this app: no browser opens.
    // It shares the memory-only session store of the sign-in page, and it closes itself when it is done.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let frame = NSRect(x: 0, y: 0, width: 500, height: 680)
        let pop = WKWebView(frame: frame, configuration: configuration)
        pop.navigationDelegate = self; pop.uiDelegate = self
        let w = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Sign in with publik"
        w.contentView = pop
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        popups.append((w, pop))
        return pop
    }
    func webViewDidClose(_ webView: WKWebView) {
        if let i = popups.firstIndex(where: { $0.1 === webView }) { let w = popups.remove(at: i).0; w.delegate = nil; w.close() }
    }
    // the bug button in the title bar: a person who cannot sign in can report that
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, .init("bug")] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, .init("bug")] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = "Report a Bug"
        item.view = PublikReport.barButton()
        return item
    }
    func windowWillClose(_ notification: Notification) {
        let w = notification.object as? NSWindow
        if let i = popups.firstIndex(where: { $0.0 === w }) { popups.remove(at: i); return }      // a person closed the small window
        print(done ? "done" : "closed"); exit(done ? 0 : 1)
    }
}

/// Without an Edit menu, Cmd+V does not paste into a page or into the report.
func editMenu() -> NSMenuItem {
    let edit = NSMenu(title: "Edit"), item = NSMenuItem()
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    item.submenu = edit
    return item
}

/// "Report a Bug" (PublikReport.swift). It gets the names of the pages and the publik install key.
/// It gets no error text and no log: such a text can hold a key, the name of a key or the address of a page.
func setUpReport() {
    let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/publik/apps/key-condom.json")
    let origin = ProcessInfo.processInfo.environment["PUBLIK_ORIGIN"]       // tests only, as in publik.py
    MainActor.assumeIsolated {
        PublikReport.installKey = {
            let c = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return (c?["key"] as? String).flatMap { $0.hasPrefix("pk_") ? $0 : nil }
        }
        if let origin, let url = URL(string: origin + "/api/report") { PublikReport.address = url }
    }
}

func runSignIn(_ text: String) {
    let origin = ProcessInfo.processInfo.environment["PUBLIK_ORIGIN"] ?? "https://publikhq.com"
    // signin=popup: this window can open the small Google / GitHub window, so the page shows those buttons first
    let asked = text + (text.contains("?") ? "&" : "?") + "signin=popup"
    guard let url = URL(string: asked), text.hasPrefix(origin + "/embed/") else {
        FileHandle.standardError.write("claw signin: only a publik sign-in page is allowed\n".data(using: .utf8)!)
        exit(64)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let menu = NSMenu()
    menu.addItem(editMenu()); app.mainMenu = menu
    setUpReport()
    PublikReport.page("Sign-in window")

    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let handler = SignIn()
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 720), configuration: config)
    web.navigationDelegate = handler; web.uiDelegate = handler
    handler.main = web
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "Sign in with publik"
    window.contentView = web
    window.delegate = handler
    let bar = NSToolbar(identifier: "signin")
    bar.delegate = handler
    window.toolbarStyle = .unifiedCompact
    window.toolbar = bar
    window.isReleasedWhenClosed = false
    window.center()
    web.load(URLRequest(url: url))
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    if let want = ProcessInfo.processInfo.environment["KEYCONDOM_TEST_PRESS"] {      // tests: press the button with this text
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            web.evaluateJavaScript("(()=>{const b=[...document.querySelectorAll('button,a')].find(e=>e.innerText.includes(\(String(reflecting: want))));if(b){b.click();return 'pressed'}return [...document.querySelectorAll('button,a')].map(e=>e.innerText).join(' | ')})()") { r, _ in
                FileHandle.standardError.write("claw signin test: \(r ?? "nil")\n".data(using: .utf8)!)
            }
        }
    }
    withExtendedLifetime(handler) { app.run() }
}

// ---------------------------------------------------------------- the app window

/// The page of the first-run window. The animation is another program, and it takes the front from this window.
/// Without this line the first click after it only brings the window back, and the button under it does nothing.
final class PageView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The first-run window: sign in, then add Key Condom to Claude Code or Codex. The page is app.html.
/// The window holds no key and reads no key. It only runs keycondom.py status / login / integrate / demo.
final class AppBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate, NSApplicationDelegate {
    let dir: URL
    weak var web: WKWebView?
    init(dir: URL) { self.dir = dir }

    func python(_ arguments: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", dir.appendingPathComponent("keycondom.py").path] + arguments
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return "{\"error\":\"python3 is not on this Mac. Install the Xcode command line tools.\"}" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let bad = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.hasPrefix("{") { return text }
        let message = p.terminationStatus == 0 ? "" : (String(data: bad, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body: [String: Any] = p.terminationStatus == 0 ? ["ok": true] : ["error": message.replacingOccurrences(of: "keycondom: ", with: "")]
        return String(data: (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let id = m["id"] as? Int, let op = m["op"] as? String else { return }
        let flags = (m["args"] as? [String] ?? []).filter { $0 == "--claude" || $0 == "--codex" }
        // demo: the page gives the place of a fake field in its own view; the overlay needs it in screen points
        var place: [String] = []
        if let r = m["rect"] as? [Double], r.count == 4, let web = self.web, let win = web.window, let main = NSScreen.screens.first {
            let content = win.contentRect(forFrameRect: win.frame)
            let x = content.minX + CGFloat(r[0]), y = main.frame.height - content.maxY + CGFloat(r[1])
            place = ["--at", "\(Int(x)),\(Int(y)),\(Int(r[2])),\(Int(r[3]))"]
        }
        if op == "quit" { NSApp.terminate(nil); return }
        if op == "report" { PublikReport.present(); return }
        if op == "step" { web?.evaluateJavaScript("window.__reply(\(id), '{\"due\":\(PublikReport.stepDue)}')", completionHandler: nil); return }
        if op == "step_card" { PublikReport.showStepOnce(in: web?.window) { [weak self] in self?.demoIsOpen != true }; return }
        if op == "page" {       // the report says which pages were open: these names only, never a text from the page
            let names = ["signin": "Sign in", "os": "Choose the computer", "agent": "Choose the agent", "steps": "Add to the agent", "demo": "Demo", "feedback": "Found a bug"]
            stepIsOpen = m["name"] as? String == "feedback"
            demoIsOpen = m["name"] as? String == "demo"
            if let name = names[m["name"] as? String ?? ""] { PublikReport.page(name) }
            return
        }
        DispatchQueue.global().async {
            var reply = "{}"
            switch op {
            case "status": reply = self.python(["status"])
            case "login": reply = self.python(["login"])
            case "integrate": reply = self.python(["integrate", "--json"] + flags)
            case "demo": reply = self.python(["demo"])
            case "demo_grab": reply = self.python(["demo", "--phase", "grab"] + place)
            case "demo_put": reply = self.python(["demo", "--phase", "put"] + place)
            case "refresh": reply = self.python(["refresh"])
            default: break
            }
            let quoted = String(data: (try? JSONSerialization.data(withJSONObject: [reply])) ?? Data("[\"{}\"]".utf8), encoding: .utf8) ?? "[\"{}\"]"
            DispatchQueue.main.async { self.web?.evaluateJavaScript("window.__reply(\(id), \(quoted)[0])", completionHandler: nil) }
        }
    }
    // the page is a local file: each other address is refused
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
    }
    /// The page with the animation is open: the card "Found a bug? Have an idea?" waits.
    private var demoIsOpen = false
    /// The page "Found a bug? Have an idea?" is open. Every way out of it counts as seen: a button, the red button, Quit.
    private var stepIsOpen = false { didSet { if oldValue, !stepIsOpen { PublikReport.stepSeen() } } }
    func applicationWillTerminate(_ notification: Notification) { stepIsOpen = false }
    // terminate, not exit: Sparkle installs a downloaded update when the app quits
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
    // the menu of the icon in the Dock
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { PublikReport.dockMenu() }
}

/// The folder of keycondom.py and app.html: Contents/Resources in an app bundle, else the folder of this binary.
func resourceDir() -> URL {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let here = exe.deletingLastPathComponent()
    let inBundle = here.deletingLastPathComponent().appendingPathComponent("Resources")
    return FileManager.default.fileExists(atPath: inBundle.appendingPathComponent("app.html").path) ? inBundle : here
}

func runApp() {
    let dir = resourceDir()
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let menu = NSMenu(), main = NSMenu(), item = NSMenuItem()
    #if SPARKLE
    // Updates: Sparkle reads the feed (SUFeedURL in Info.plist), checks the signature of the download, and installs it.
    let updates = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    let check = NSMenuItem(title: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
    check.target = updates
    main.addItem(check)
    main.addItem(NSMenuItem.separator())
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { updates.updater.checkForUpdatesInBackground() }
    #endif
    main.addItem(withTitle: "Quit Key Condom", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.submenu = main; menu.addItem(item); menu.addItem(editMenu()); app.mainMenu = menu
    setUpReport()
    MainActor.assumeIsolated { PublikReport.addToHelpMenu() }

    let bridge = AppBridge(dir: dir)
    app.delegate = bridge
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(bridge, name: "kc")
    // Not higher than the room between the menu bar and the Dock (28 is the title bar): the last button must not lie behind the Dock. The page scrolls.
    let frame = NSRect(x: 0, y: 0, width: 600, height: min(790, (NSScreen.main?.visibleFrame.height ?? 818) - 28))
    let web = PageView(frame: frame, configuration: config)
    web.navigationDelegate = bridge
    bridge.web = web
    let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Key Condom"
    window.contentView = web
    window.delegate = bridge
    window.isReleasedWhenClosed = false
    window.center()
    var page = dir.appendingPathComponent("app.html")
    let file = page
    if ProcessInfo.processInfo.environment["KEYCONDOM_AUTODEMO"] != nil, var c = URLComponents(url: page, resolvingAgainstBaseURL: false) {
        c.queryItems = [URLQueryItem(name: "autodemo", value: "1")]      // tests: the demo starts with no click
        page = c.url ?? page
    }
    web.loadFileURL(page, allowingReadAccessTo: file)
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    withExtendedLifetime(bridge) { app.run() }
}

// ---------------------------------------------------------------- test sheets (no window)

func writePNG(_ g: CGContext, _ path: String) {
    guard let img = g.makeImage() else { return }
    let rep = NSBitmapImageRep(cgImage: img)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
func bitmap(_ w: Int, _ h: Int) -> CGContext {
    let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.translateBy(x: 0, y: CGFloat(h)); g.scaleBy(x: 1, y: -1)
    return g
}
func runFrames(_ dir: String) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let tw: CGFloat = 400, th: CGFloat = 330, z: CGFloat = 2
    let source = CGRect(x: 24, y: 150, width: 260, height: 26), field = CGRect(x: 60, y: 282, width: 200, height: 34)
    let times: [Double] = [0.9, 1.9, 2.25, 2.5, 2.68, 2.8, 2.92, 3.02, 3.1, 3.22,
                           3.5, 3.8, 4.3, 6.75, 6.95, 7.15, 7.45, 9.7, 10.05, 10.5]
    let sim = Sim(home: CGPoint(x: 330, y: 80))
    var contact = -1.0
    sim.onContact = { _ in contact = sim.t }
    sim.grab(name: "demo", source: source, count: 20)
    let g = bitmap(Int(tw * 5 * z), Int(th * 4 * z))
    g.scaleBy(x: z, y: z)
    var next = 0, putSent = false
    while next < times.count {
        if sim.t >= 5.6 && !putSent { sim.put(id: "1", rect: field, count: 20); sim.drop(name: "demo"); putSent = true }
        sim.step(1.0 / 120)
        if sim.t >= times[next] {
            let col = CGFloat(next % 5), row = CGFloat(next / 5), dark = (next / 5) % 2 == 1
            g.saveGState()
            g.translateBy(x: col * tw, y: row * th)
            g.clip(to: CGRect(x: 0, y: 0, width: tw, height: th))
            g.setFillColor(dark ? rgb(30, 31, 36) : rgb(244, 244, 246)); g.fill(CGRect(x: 0, y: 0, width: tw, height: th))
            g.setFillColor(dark ? rgb(52, 54, 62) : rgb(255, 255, 255))
            g.setStrokeColor(dark ? rgb(80, 82, 92) : rgb(200, 200, 206)); g.setLineWidth(1)
            for r in [field, source] {
                let p = CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)
                g.addPath(p); g.fillPath(); g.addPath(p); g.strokePath()
            }
            sim.draw(g)
            g.restoreGState()
            next += 1
        }
    }
    writePNG(g, dir + "/sheet.png")

    // close view: full at rest, in a shake, in the flip
    let c = bitmap(1600, 640)
    for (i, col) in [rgb(244, 244, 246), rgb(58, 110, 190), rgb(30, 31, 36), rgb(244, 244, 246)].enumerated() {
        c.setFillColor(col); c.fill(CGRect(x: i * 400, y: 0, width: 400, height: 640))
    }
    c.scaleBy(x: 3, y: 3)
    for i in 0..<4 {
        let s = Sim(home: CGPoint(x: 66 + CGFloat(i) * 133.3, y: 80))
        s.alpha.x = 1; s.alpha.to = 1; s.seed = UInt64(77 + i * 13)
        s.showWrapped(20)
        if i == 1 { s.shakeRot = 0.28; s.bend.x = -11; s.bend2.x = 4; s.act = 1; s.flutter = 2 }
        if i == 3 { s.evert = 0.3; s.bend.x = 5; s.act = 0.8; s.load = .pour; s.loadT = 0; for k in s.glyphs.indices { s.glyphs[k].delay = 9 }; s.step(1.0 / 120); s.step(1.0 / 120) }
        s.draw(c)
    }
    writePNG(c, dir + "/close.png")
    print("contact at \(contact) s; wrote \(dir)/sheet.png and close.png")
}

// ---------------------------------------------------------------- main

@main struct Claw {
    static func main() {
        let args = CommandLine.arguments
        switch args.count > 1 ? args[1] : "" {
        case "daemon": runDaemon()
        case "rect": cmdRect()
        case "fields": cmdFields()
        case "focus" where args.count > 2: cmdFocus(args[2])
        case "value" where args.count > 2: cmdValue(args[2])
        case "pastekey": cmdPasteKey()
        case "trust":
            let ok = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            emit(["trusted": ok])
        case "app": runApp()
        case "" where CommandLine.arguments[0].contains(".app/Contents/MacOS/"): runApp()
        case "signin" where args.count > 2: runSignIn(args[2])
        case "frames" where args.count > 2: runFrames(args[2])
        default:
            FileHandle.standardError.write("usage: claw daemon|rect|fields|focus <sel>|value <sel>|pastekey|trust|signin <url>|frames <dir>\n".data(using: .utf8)!)
            exit(64)
        }
    }
}
