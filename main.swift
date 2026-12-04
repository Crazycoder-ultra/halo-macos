import Cocoa
import ScreenCaptureKit
import CoreMedia
import QuartzCore
import ServiceManagement
import MetalKit
import NaturalLanguage

// MARK: - Settings

enum S {
    static let d = UserDefaults.standard
    static func num(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
    static var fullscreen = false                       // runtime state, not saved
    static var smart: Bool { num("smart", 1) > 0 }
    private static var auto: Bool { fullscreen && smart }
    static var thickness: CGFloat { auto ? Auto.thickness : CGFloat(num("thickness", 3)) }
    static var glow: CGFloat { auto ? Auto.glow : CGFloat(num("glow", 1)) }
    static var sensitivity: Double { num("sensitivity", 1) }
    static var wave: Double { auto ? 1 : num("wave", 1) }
    static var palette: Int { Int(num("palette", 0)) }
    static var enabled: Bool { num("enabled", 1) > 0 }
    static var musicSync: Bool { num("music", 1) > 0 }
    static var autoHide: Bool { num("auto", 1) > 0 }
    static var lockScreen: Bool { num("lock", 1) > 0 }
    static var hoverHide: Bool { num("hover", 1) > 0 }
    static var flipWave: Bool { num("flip", 0) > 0 }
    static var wordStack: Bool { false }                  // lyrics are shown line by line, as timed by the database
    static var symbols: Bool { num("symbols", 1) > 0 }
    static var pronunciation: Bool { num("pron", 1) > 0 }
}

/// Settings the app picks by itself in Full Screen mode (from tempo and energy).
enum Auto {
    static var thickness: CGFloat = 4
    static var glow: CGFloat = 1.2
}

// MARK: - Colors

typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)
func hex(_ h: UInt32) -> RGB { (CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255, CGFloat(h & 255) / 255) }
func mix(_ a: RGB, _ b: RGB, _ t: CGFloat) -> RGB { (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t) }

func hsv(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> RGB {
    let hh = (h - floor(h)) * 6, i = Int(hh), f = hh - CGFloat(i)
    let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
    switch i % 6 {
    case 0: return (v, t, p)
    case 1: return (q, v, p)
    case 2: return (p, v, t)
    case 3: return (p, q, v)
    case 4: return (t, p, v)
    default: return (v, p, q)
    }
}

func toHSV(_ c: RGB) -> (h: CGFloat, s: CGFloat, v: CGFloat) {
    let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
    var h: CGFloat = 0
    if d > 0 {
        if mx == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == c.g { h = (c.b - c.r) / d + 2 }
        else { h = (c.r - c.g) / d + 4 }
        h /= 6; if h < 0 { h += 1 }
    }
    return (h, mx == 0 ? 0 : d / mx, mx)
}

/// Cyclic gradient lookup (q wraps around).
func sample(_ stops: [RGB], _ q: CGFloat) -> RGB {
    let n = stops.count
    if n == 1 { return stops[0] }
    let x = (q - floor(q)) * CGFloat(n), i = Int(x) % n, f = x - floor(x)
    return mix(stops[i], stops[(i + 1) % n], f)
}

enum Kind { case stops([RGB]), rainbow, spectrum, album }
struct Palette { let name: String; let kind: Kind }

let defaultStops: [RGB] = [hex(0x33FFB3), hex(0x804DFF), hex(0xFF4FA3)]
let palettes: [Palette] = [
    Palette(name: "Album Art (Auto)", kind: .album),
    Palette(name: "Spectrum (by frequency)", kind: .spectrum),
    Palette(name: "Rainbow", kind: .rainbow),
    Palette(name: "Aurora", kind: .stops([hex(0x33FFB3), hex(0x804DFF)])),
    Palette(name: "Sunset", kind: .stops([hex(0xFF7333), hex(0xFF2680)])),
    Palette(name: "Ocean", kind: .stops([hex(0x1A99FF), hex(0x1AFFE6)])),
    Palette(name: "Ember", kind: .stops([hex(0xFFCC33), hex(0xFF3319)])),
    Palette(name: "Neon", kind: .stops([hex(0xFF2BD6), hex(0x2BF5FF)])),
    Palette(name: "Vaporwave", kind: .stops([hex(0xFF71CE), hex(0x01CDFE), hex(0xB967FF)])),
    Palette(name: "Galaxy", kind: .stops([hex(0x4B2BFF), hex(0xB52BFF), hex(0xFF4FA3), hex(0x2B8CFF)])),
    Palette(name: "Forest", kind: .stops([hex(0x3DFF7A), hex(0xC8FF3D)])),
    Palette(name: "Lava", kind: .stops([hex(0xFF1E1E), hex(0xFF8A1E), hex(0xFFD21E)])),
    Palette(name: "Ice", kind: .stops([hex(0xFFFFFF), hex(0x7FDBFF), hex(0x3D7BFF)])),
    Palette(name: "Sakura", kind: .stops([hex(0xFFB7D5), hex(0xFFFFFF), hex(0xFF7AB6)])),
    Palette(name: "Gold", kind: .stops([hex(0xFFE08A), hex(0xFFB000)])),
    Palette(name: "Mono", kind: .stops([hex(0xFFFFFF), hex(0x8C8C8C)]))
]

/// Pulls 3 vivid colors out of album artwork (dominant hue clusters, boosted for glow).
func extractColors(_ img: NSImage) -> [RGB] {
    guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
    let w = 32, h = 32
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ok = px.withUnsafeMutableBytes { buf -> Bool in
        guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    guard ok else { return [] }
    let bins = 12
    var wt = [CGFloat](repeating: 0, count: bins), sr = wt, sg = wt, sb = wt
    var satSum: CGFloat = 0, count: CGFloat = 0
    for i in 0..<(w * h) {
        let c: RGB = (CGFloat(px[i * 4]) / 255, CGFloat(px[i * 4 + 1]) / 255, CGFloat(px[i * 4 + 2]) / 255)
        let hv = toHSV(c)
        satSum += hv.s; count += 1
        if hv.v < 0.2 { continue }
        let weight = hv.s * hv.s * hv.v + 0.01
        let b = min(bins - 1, Int(hv.h * CGFloat(bins)))
        wt[b] += weight; sr[b] += c.r * weight; sg[b] += c.g * weight; sb[b] += c.b * weight
    }
    let silver = [hex(0xFFFFFF), hex(0xB8C4D9), hex(0x8FA3C7), hex(0xE6ECF5), hex(0x6F84AD)]
    if satSum / max(1, count) < 0.12 { return silver }               // grayscale artwork -> cool silvers
    let order = (0..<bins).sorted { wt[$0] > wt[$1] }
    guard wt[order[0]] > 0 else { return silver }
    func color(_ b: Int) -> RGB {
        let avg: RGB = (sr[b] / wt[b], sg[b] / wt[b], sb[b] / wt[b])
        let hv = toHSV(avg)
        return hsv(hv.h, min(1, max(hv.s, 0.6)), min(1, max(hv.v, 0.85)))
    }
    func far(_ a: Int, _ b: Int) -> Bool { let d = abs(a - b); return min(d, bins - d) >= 2 }
    var picked = [order[0]]
    for b in order.dropFirst() where picked.count < 5 && wt[b] > wt[order[0]] * 0.06 {
        if picked.allSatisfy({ far($0, b) }) { picked.append(b) }
    }
    var out = picked.map(color)
    var k = 0
    while out.count < 5 {                                            // thin artwork: fill with shifted shades of what we have
        let hv = toHSV(out[k % picked.count])
        out.append(hsv(hv.h + 0.06 * CGFloat(k + 1), max(0.5, hv.s - 0.1), k % 2 == 0 ? 1 : 0.8))
        k += 1
    }
    return out
}

// MARK: - Audio analysis + animation engine

struct Ripple { let t0: Double; let up: Bool; let strength: Double }

struct FrameData {
    var now: Double
    var level: CGFloat
    var hueRot: CGFloat
    var energy: Double
    var presence: Float
    var bpm: Double
    var beatPhase: Double
    var bands: [Double]
    var ripples: [Ripple]
    var color: (CGFloat, CGFloat) -> RGB
}

let winN = 2048, hopN = 1024
let bandFreqs: [Double] = [50, 80, 120, 180, 270, 420, 650, 1000, 1600, 2600, 4200, 7000, 11000]
let nb = bandFreqs.count

final class Engine: NSObject, SCStreamOutput {
    static let shared = Engine()
    var stream: SCStream?
    let audioQ = DispatchQueue(label: "halo.audio")
    var statusItem: NSMenuItem?
    var onVisible: ((Bool) -> Void)?
    var shown = true
    var views: [GlowView] = []

    // audio thread
    private var ring = [Float](repeating: 0, count: winN)
    private var rpos = 0, sinceHop = 0
    private var energyAcc = 0.0
    private var peaks = [Double](repeating: 1e-4, count: nb)
    private let hann: [Float] = (0..<winN).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(winN - 1)) }
    private let coeffs: [Double] = bandFreqs.map { 2 * cos(2 * Double.pi * $0 / 48000) }
    private let lock = NSLock()
    private var rawBands = [Double](repeating: 0, count: nb)
    private var lastSound = 0.0
    private let onsetN = 512
    private var onset = [Double](repeating: 0, count: 512)
    private var onsetPos = 0
    private var prevOut = [Double](repeating: 0, count: nb)
    private var bpmNow = 0.0, bpmCand = 0.0, bpmCount = 0, bpmPub = 0.0
    var fsView: FullscreenView?
    private var phaseRef = 0.0, autoTick = 0

    // main thread
    private var smooth = [Double](repeating: 0, count: nb)
    private var ripples: [Ripple] = []
    private var bassAvg = 0.0, treAvg = 0.0, lastBeat = 0.0, lastHat = 0.0, pulse = 0.0
    private var level: CGFloat = 0, hueRot: CGFloat = 0, presence: CGFloat = 0
    private var energy = 0.0
    var albumTarget: [RGB] = []
    private var albumNow: [RGB] = []

    func setStatus(_ t: String) { DispatchQueue.main.async { self.statusItem?.title = t } }

    func start() {
        beginCapture()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in self.tick() }
        RunLoop.main.add(t, forMode: .common)
    }

    func beginCapture() {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first else { throw NSError(domain: "halo", code: 1) }
                let cfg = SCStreamConfiguration()
                cfg.capturesAudio = true
                cfg.excludesCurrentProcessAudio = true
                cfg.sampleRate = 48000
                cfg.channelCount = 2
                cfg.width = 2; cfg.height = 2
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: nil)
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQ)
                try await s.startCapture()
                stream = s
                setStatus("Audio: listening \u{2713}")
            } catch {
                NSLog("Halo capture error: \(error)")
                setStatus("Audio: no permission \u{2014} click to fix")
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.beginCapture() }
            }
        }
    }

    // MARK: audio thread

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid else { return }
        try? sb.withAudioBufferList { list, _ in
            guard let buf = list.first, let p = buf.mData?.assumingMemoryBound(to: Float.self) else { return }
            let ch = max(1, Int(buf.mNumberChannels))
            let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size / ch
            for i in 0..<n { push(p[i * ch]) }
        }
    }

    private func push(_ x: Float) {
        ring[rpos] = x; rpos = (rpos + 1) % winN
        energyAcc += Double(x * x); sinceHop += 1
        if sinceHop >= hopN { analyze(); sinceHop = 0; energyAcc = 0 }
    }

    /// 13-band spectrum (Goertzel) with per-band auto-gain.
    private func analyze() {
        let rms = (energyAcc / Double(hopN)).squareRoot()
        var frame = [Double](repeating: 0, count: winN)
        for i in 0..<winN { frame[i] = Double(ring[(rpos + i) % winN] * hann[i]) }
        let gate = min(1, rms / 0.004)
        var out = [Double](repeating: 0, count: nb)
        for b in 0..<nb {
            let c = coeffs[b]
            var s1 = 0.0, s2 = 0.0
            for i in 0..<winN { let s = frame[i] + c * s1 - s2; s2 = s1; s1 = s }
            let pw = max(0, s1 * s1 + s2 * s2 - c * s1 * s2)
            let amp = pw.squareRoot() / Double(winN)
            peaks[b] = max(peaks[b] * 0.998, amp, 1e-5)
            out[b] = pow(amp / peaks[b], 0.8) * gate
        }
        var flux = 0.0
        for b in 0..<nb { flux += max(0, out[b] - prevOut[b]) }
        prevOut = out
        onset[onsetPos % onsetN] = flux; onsetPos += 1
        if onsetPos % 47 == 0 { estimateBPM() }
        lock.lock(); rawBands = out; lock.unlock()
        if rms > 0.0015 { lastSound = Date().timeIntervalSinceReferenceDate }
    }

    /// Tempo from the autocorrelation of onset strength over the last ~8 s.
    private func estimateBPM() {
        let n = 384
        guard onsetPos >= n else { return }
        var o = [Double](repeating: 0, count: n)
        for i in 0..<n { o[i] = onset[(onsetPos - n + i) % onsetN] }
        let mean = o.reduce(0, +) / Double(n)
        for i in 0..<n { o[i] -= mean }
        var acf0 = 0.0
        for i in 0..<n { acf0 += o[i] * o[i] }
        guard acf0 > 1e-4 else { return }
        let fps = 48000.0 / Double(hopN)
        let lagMin = Int(fps * 60 / 190), lagMax = Int(fps * 60 / 60)
        var vals = [Double](repeating: 0, count: lagMax + 2)
        var best = 0, bestV = -1.0
        for lag in lagMin...lagMax {
            var sum = 0.0
            for i in lag..<n { sum += o[i] * o[i - lag] }
            sum /= Double(n - lag)
            let bpm = 60 * fps / Double(lag)
            let prior = exp(-pow(log2(bpm / 120), 2) / (2 * 0.6 * 0.6))   // people favour tempos near 120
            vals[lag] = sum * prior
            if vals[lag] > bestV { bestV = vals[lag]; best = lag }
        }
        guard best > lagMin, best < lagMax, bestV / (acf0 / Double(n)) > 0.1 else { return }
        let a = vals[best - 1], b = vals[best], c = vals[best + 1]
        let denom = a - 2 * b + c
        let shift = denom != 0 ? 0.5 * (a - c) / denom : 0
        let est = 60 * fps / (Double(best) + shift)
        if bpmNow == 0 { bpmNow = est }
        else if abs(est - bpmNow) / bpmNow < 0.05 { bpmNow += (est - bpmNow) * 0.3; bpmCount = 0 }
        else {
            if abs(est - bpmCand) / max(bpmCand, 1) < 0.05 { bpmCount += 1 } else { bpmCand = est; bpmCount = 1 }
            if bpmCount >= 3 { bpmNow = est; bpmCount = 0 }
        }
        lock.lock(); bpmPub = bpmNow; lock.unlock()
    }

    // MARK: main thread

    private func avg(_ r: Range<Int>) -> Double { smooth[r].reduce(0, +) / Double(r.count) }

    func tick() {
        let now = Date().timeIntervalSinceReferenceDate
        let heard = now - lastSound < 6
        let wantOn = S.fullscreen || !S.musicSync || !S.autoHide || heard
        presence += ((wantOn ? 1 : 0) - presence) * (wantOn ? 0.08 : 0.03)
        if !wantOn && presence < 0.01 {
            if shown { shown = false; onVisible?(false) }
            return
        }
        if !shown { shown = true; onVisible?(true) }

        lock.lock(); let raw = rawBands; let bpm = bpmPub; lock.unlock()
        let sens = S.sensitivity
        if S.musicSync {
            for i in 0..<nb {
                let t = min(1, raw[i] * sens)
                smooth[i] += (t - smooth[i]) * (t > smooth[i] ? 0.55 : 0.12)
            }
        } else {
            for i in 0..<nb { smooth[i] = 0.4 + 0.2 * sin(now * 0.9 + Double(i) * 0.6) }
        }
        let bass = avg(0..<3), mid = avg(3..<9), tre = avg(9..<nb)

        if S.musicSync {
            bassAvg = bassAvg * 0.96 + bass * 0.04
            if bass > bassAvg * 1.3, bass > 0.35, now - lastBeat > 0.18 {
                lastBeat = now; pulse = 1; syncPhase(now, bpm)
                ripples.append(Ripple(t0: now, up: true, strength: min(1, bass)))      // kicks travel bottom -> top
            }
            treAvg = treAvg * 0.95 + tre * 0.05
            if tre > treAvg * 1.5, tre > 0.3, now - lastHat > 0.12 {
                lastHat = now
                ripples.append(Ripple(t0: now, up: false, strength: min(1, tre) * 0.8)) // hats travel top -> bottom
            }
        }
        pulse *= 0.9
        ripples.removeAll { now - $0.t0 > 1.0 }
        if ripples.count > 8 { ripples.removeFirst(ripples.count - 8) }

        let target: CGFloat = S.musicSync ? CGFloat(min(1, bass * 0.55 + mid * 0.35 + tre * 0.2) + pulse * 0.3) : 0.4
        level += (target - level) * (target > level ? 0.5 : 0.12)
        energy += (Double(level) - energy) * 0.003
        hueRot += 0.0003 + CGFloat(energy) * 0.0012

        if albumTarget.count == 5 {
            if albumNow.count != 5 { albumNow = albumTarget }
            else { for i in 0..<5 { albumNow[i] = mix(albumNow[i], albumTarget[i], 0.04) } }
        }

        autoTick += 1
        if S.fullscreen && autoTick > 600 { decideAuto() }

        let fd = FrameData(now: now, level: level, hueRot: hueRot, energy: energy, presence: Float(presence),
                           bpm: bpm, beatPhase: phaseOf(now, bpm), bands: smooth, ripples: ripples, color: colorFn())
        views.forEach { $0.update(fd) }
        fsView?.update(fd)
    }

    /// Beat clock locked to the detected tempo and nudged toward each real kick.
    private func phaseOf(_ now: Double, _ bpm: Double) -> Double {
        let p = (now - phaseRef) * ((bpm > 0 ? bpm : 100) / 60)
        return p - floor(p)
    }
    private func syncPhase(_ now: Double, _ bpm: Double) {
        let p = phaseOf(now, bpm), f = (bpm > 0 ? bpm : 100) / 60
        phaseRef += (p > 0.5 ? p - 1 : p) / f * 0.25
    }

    /// Full Screen mode: the app picks glow and edge settings from the song's tempo and energy.
    func decideAuto() {
        autoTick = 0
        lock.lock(); let bpm = bpmPub; lock.unlock()
        let b = bpm > 0 ? bpm : 100, e = min(1, energy * 1.6)
        let thick = (3 + e * 3).rounded()
        let glow = ((1.7 - (b - 60) / 120 * 0.8) * (0.85 + 0.3 * e) * 10).rounded() / 10   // slow songs: wider, calmer glow
        if abs(CGFloat(thick) - Auto.thickness) >= 1 { Auto.thickness = CGFloat(thick) }
        if abs(CGFloat(glow) - Auto.glow) >= 0.2 { Auto.glow = CGFloat(glow) }
    }

    private func colorFn() -> (CGFloat, CGFloat) -> RGB {
        let p = palettes[min(S.palette, palettes.count - 1)]
        switch p.kind {
        case .stops(let st): return { q, _ in sample(st, q) }
        case .rainbow: return { q, _ in hsv(q, 0.85, 1) }
        case .spectrum: return { _, s in hsv(0.72 * s, 0.85, 1) }
        case .album:
            let st = albumNow.count == 5 ? albumNow : defaultStops
            return { q, _ in sample(st, q) }
        }
    }
}

// MARK: - Glow rendering (GPU layers, continuous Apple-style corners)

/// Rounded rect with "continuous" (squircle-like) corners: curvature eases in and out
/// instead of snapping from straight to circular like a plain rounded rect.
func squircle(_ r: CGRect, radius: CGFloat) -> CGPath {
    let a = max(1, min(radius * 1.45, min(r.width, r.height) / 2))
    let e: CGFloat = 2.0 / 3.2
    let p = CGMutablePath()
    func corner(_ cx: CGFloat, _ cy: CGFloat, _ ix: CGFloat, _ iy: CGFloat, reversed: Bool) {
        let steps = 20
        for k in 0...steps {
            let t = CGFloat(reversed ? steps - k : k) / CGFloat(steps) * .pi / 2
            let u = pow(cos(t), e), v = pow(sin(t), e)
            let pt = CGPoint(x: cx + ix * a * (1 - u), y: cy + iy * a * (1 - v))
            if p.isEmpty { p.move(to: pt) } else { p.addLine(to: pt) }
        }
    }
    corner(r.minX, r.minY, 1, 1, reversed: false)
    corner(r.maxX, r.minY, -1, 1, reversed: true)
    corner(r.maxX, r.maxY, -1, -1, reversed: false)
    corner(r.minX, r.maxY, 1, -1, reversed: true)
    p.closeSubpath()
    return p
}

/// Alpha mask for the glow, built from nested rings. Rings get rounder the deeper they go,
/// so a wide glow melts into a smooth curve instead of a boxy frame. Rendered once per settings change.
func makeMask(size: CGSize, scale: CGFloat, thickness: CGFloat, spread: CGFloat, rim: Bool) -> CGImage? {
    let W = Int(size.width * scale), H = Int(size.height * scale)
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    ctx.setBlendMode(.copy)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(1)
    let full = CGRect(origin: .zero, size: size)
    let depth = max(spread * 1.6, rim ? thickness + 8 : 0)
    var d = depth
    while d >= 0 {
        var a: CGFloat = 0
        if spread >= 2 { a = exp(-pow(d / (spread * 0.5), 1.7)) * 0.9 }
        if rim {
            let ra: CGFloat = d <= thickness ? 1 : exp(-pow((d - thickness) / 1.5, 2))
            a = max(a, ra)
        }
        ctx.setStrokeColor(CGColor(red: a, green: a, blue: a, alpha: a))
        ctx.addPath(squircle(full.insetBy(dx: d, dy: d), radius: 16 + d))
        ctx.strokePath()
        d -= 0.5
    }
    return ctx.makeImage()
}

final class GlowView: NSView {
    private let N = 96
    private let narrow = CALayer(), wide = CALayer()
    private let narrowG = CAGradientLayer(), wideG = CAGradientLayer()
    private let vC = CALayer(), hC = CALayer()
    private let vMask = CAGradientLayer(), hMask = CAGradientLayer()
    private var sig = "", gen = 0
    private var pending: DispatchWorkItem?
    private let scale: CGFloat
    private let screenFrame: CGRect
    private var sPos: [CGFloat] = []                  // perimeter position per gradient stop: 0 = bottom centre, 1 = top centre
    private var off: [CGFloat] = [0, 0, 0, 0]       // top, bottom, left, right (0 = shown, 1 = hidden)
    private var lastEdge: [CGFloat] = [-1, -1, -1, -1, -1]

    init(frame: NSRect, scale: CGFloat, screenFrame: CGRect) {
        self.scale = scale
        self.screenFrame = screenFrame
        super.init(frame: frame)
        wantsLayer = true
        vC.frame = bounds; hC.frame = bounds
        vMask.frame = bounds; hMask.frame = bounds
        vMask.startPoint = CGPoint(x: 0.5, y: 0); vMask.endPoint = CGPoint(x: 0.5, y: 1)
        hMask.startPoint = CGPoint(x: 0, y: 0.5); hMask.endPoint = CGPoint(x: 1, y: 0.5)
        vC.mask = vMask; hC.mask = hMask
        vC.addSublayer(hC)
        layer?.addSublayer(vC)

        // map each conic-gradient stop (angle from centre) to where its ray lands on the screen perimeter
        let hw = frame.width / 2, hh = frame.height / 2
        let locs = (0...N).map { NSNumber(value: Double($0) / Double(N)) }
        for k in 0...N {
            let phi = 2 * CGFloat.pi * CGFloat(k) / CGFloat(N)
            let dx = abs(sin(phi)), dy = -cos(phi)
            let tx = dx > 1e-6 ? hw / dx : CGFloat.infinity
            let ty = abs(dy) > 1e-6 ? hh / abs(dy) : CGFloat.infinity
            let t = min(tx, ty), px = dx * t, py = dy * t
            let a: CGFloat
            if tx <= ty { a = hw + (py + hh) }
            else if dy < 0 { a = px }
            else { a = hw + 2 * hh + (hw - px) }
            sPos.append(min(1, a / (2 * hw + 2 * hh)))
        }

        let side = hypot(frame.width, frame.height)
        for (c, g) in [(narrow, narrowG), (wide, wideG)] {
            c.frame = bounds
            g.type = .conic
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 0.5, y: 0)
            g.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            g.position = CGPoint(x: bounds.midX, y: bounds.midY)
            g.locations = locs
            let m = CALayer()
            m.frame = bounds; m.contentsGravity = .resize; m.contentsScale = scale
            c.mask = m
            c.addSublayer(g)
            hC.addSublayer(c)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Called every frame: only cheap property changes, all composited on the GPU.
    func update(_ f: FrameData) {
        let s = "\(S.thickness)-\(S.glow)"
        if s != sig { sig = s; scheduleRebuild() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.opacity = f.presence
        updateEdges()

        let wave = S.wave, flip = S.flipWave
        var cn: [CGColor] = [], cw: [CGColor] = []
        cn.reserveCapacity(N + 1); cw.reserveCapacity(N + 1)
        for k in 0...N {
            let s = flip ? 1 - sPos[k] : sPos[k]
            // spectrum along the perimeter: bass at the bottom, mids up the sides, highs across the top
            let x = Double(s) * Double(nb - 1)
            let i = min(nb - 2, Int(x)), fr = x - Double(i)
            let spec = f.bands[i] * (1 - fr) + f.bands[i + 1] * fr
            // beat ripples: kicks run bottom -> top, hi-hats run top -> bottom
            var rip = 0.0
            for r in f.ripples {
                let age = f.now - r.t0
                if age < 0.95 {
                    let prog = age / 0.95
                    let ctr = r.up ? prog : 1 - prog
                    let d = (Double(s) - ctr) / 0.14
                    rip += r.strength * exp(-d * d) * pow(1 - prog, 0.7) * 0.9
                }
            }
            // slow carrier wave so the edge always flows
            let carrier = 0.12 * sin(2 * Double.pi * (Double(s) * 2.5 - f.now * 0.5 * (0.6 + f.energy))) * Double(f.level)
            let pattern = spec * 0.85 + rip + carrier
            let m = wave * pattern + (1 - wave) * Double(f.level)
            let v = CGFloat(min(1, 0.22 + 0.78 * max(0, m)))

            let q = CGFloat(k) / CGFloat(N) + f.hueRot
            var c = f.color(q, s)
            c = mix(c, (1, 1, 1), min(0.5, max(0, v - 0.7) * 1.4))      // hot spots bloom toward white
            cn.append(CGColor(red: c.r, green: c.g, blue: c.b, alpha: v))
            cw.append(CGColor(red: c.r, green: c.g, blue: c.b, alpha: pow(v, 2.2) * 0.9))
        }
        narrowG.colors = cn
        wideG.colors = cw
        CATransaction.commit()
    }

    /// When the cursor gets close to a screen edge, that side fades away (and fades back when it leaves).
    private func updateEdges() {
        var tgt: [CGFloat] = [0, 0, 0, 0]
        let m = NSEvent.mouseLocation, f = screenFrame
        if S.hoverHide && f.insetBy(dx: -2, dy: -2).contains(m) {
            let trig = 26 + S.thickness
            if f.maxY - m.y < trig { tgt[0] = 1 }
            if m.y - f.minY < trig { tgt[1] = 1 }
            if m.x - f.minX < trig { tgt[2] = 1 }
            if f.maxX - m.x < trig { tgt[3] = 1 }
        }
        for i in 0..<4 { off[i] += (tgt[i] - off[i]) * (tgt[i] > off[i] ? 0.3 : 0.08) }

        let len = min(220, 50 + S.glow * 60)
        let cur = off + [len]
        var changed = false
        for i in 0..<5 where abs(cur[i] - lastEdge[i]) > 0.002 { changed = true }
        guard changed else { return }
        lastEdge = cur
        edgeGradient(vMask, lo: off[1], hi: off[0], frac: len / bounds.height)
        edgeGradient(hMask, lo: off[2], hi: off[3], frac: len / bounds.width)
    }

    private func edgeGradient(_ g: CAGradientLayer, lo: CGFloat, hi: CGFloat, frac: CGFloat) {
        let f = min(0.45, frac)
        var colors: [CGColor] = [], locs: [NSNumber] = []
        func ease(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
        for k in 0...6 {
            let t = CGFloat(k) / 6
            colors.append(CGColor(gray: 1, alpha: 1 - lo * (1 - ease(t))))
            locs.append(NSNumber(value: Double(t * f)))
        }
        for k in stride(from: 6, through: 0, by: -1) {
            let t = CGFloat(k) / 6
            colors.append(CGColor(gray: 1, alpha: 1 - hi * (1 - ease(t))))
            locs.append(NSNumber(value: Double(1 - t * f)))
        }
        g.colors = colors; g.locations = locs
    }

    private func scheduleRebuild() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.rebuild() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: item)
    }

    private func rebuild() {
        gen += 1
        let my = gen, size = bounds.size, scale = self.scale, t = S.thickness, g = S.glow
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let n = makeMask(size: size, scale: scale, thickness: t, spread: g * 14, rim: true)
            let w = makeMask(size: size, scale: scale, thickness: t, spread: g * 70, rim: false)
            DispatchQueue.main.async {
                guard let self = self, my == self.gen else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.narrow.mask?.contents = n
                self.wide.mask?.contents = w
                CATransaction.commit()
            }
        }
    }
}

// MARK: - Lock screen / screen saver (private CGS/SkyLight APIs, may break on OS updates)

enum LockSpace {
    typealias ConnFn = @convention(c) () -> Int32
    typealias CreateFn = @convention(c) (Int32, Int, CFDictionary?) -> UInt
    typealias LevelFn = @convention(c) (Int32, UInt, Int) -> Void
    typealias ShowFn = @convention(c) (Int32, CFArray) -> Void
    typealias AddFn = @convention(c) (Int32, CFArray, CFArray) -> Void

    static func sym<T>(_ names: [String], as: T.Type) -> T? {
        let me = dlopen(nil, RTLD_LAZY)
        let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        for n in names {
            if let p = dlsym(me, n) ?? (sky != nil ? dlsym(sky, n) : nil) { return unsafeBitCast(p, to: T.self) }
        }
        return nil
    }

    static let space: UInt? = {
        guard let conn = sym(["CGSMainConnectionID", "SLSMainConnectionID"], as: ConnFn.self),
              let create = sym(["CGSSpaceCreate", "SLSSpaceCreate"], as: CreateFn.self),
              let level = sym(["CGSSpaceSetAbsoluteLevel", "SLSSpaceSetAbsoluteLevel"], as: LevelFn.self),
              let show = sym(["CGSShowSpaces", "SLSShowSpaces"], as: ShowFn.self) else {
            NSLog("Halo: lock screen APIs unavailable"); return nil
        }
        let c = conn()
        let sp = create(c, 1, nil)
        level(c, sp, 2147483647)
        show(c, [NSNumber(value: sp)] as CFArray)
        return sp
    }()

    static func add(_ windows: [NSWindow]) {
        guard S.lockScreen, let sp = space,
              let conn = sym(["CGSMainConnectionID", "SLSMainConnectionID"], as: ConnFn.self),
              let add = sym(["CGSAddWindowsToSpaces", "SLSAddWindowsToSpaces"], as: AddFn.self) else { return }
        add(conn(), windows.map { NSNumber(value: $0.windowNumber) } as CFArray, [NSNumber(value: sp)] as CFArray)
    }
}

// MARK: - Now playing + synced lyrics

struct LyricWord { let text: String; let start: Double; let end: Double; let rom: String? }
struct LyricLine { let start: Double; let words: [LyricWord] }

func syllables(_ word: String) -> Int {
    let vowels = Set("aeiouy\u{e0}\u{e1}\u{e2}\u{e4}\u{e3}\u{e5}\u{e8}\u{e9}\u{ea}\u{eb}\u{ec}\u{ed}\u{ee}\u{ef}\u{f2}\u{f3}\u{f4}\u{f6}\u{f5}\u{f9}\u{fa}\u{fb}\u{fc}\u{fd}\u{ff}")
    let w = word.lowercased()
    var count = 0, prev = false
    for ch in w { let v = vowels.contains(ch); if v && !prev { count += 1 }; prev = v }
    if count > 1 && w.hasSuffix("e") && !w.hasSuffix("le") { count -= 1 }
    return max(1, count)
}

func detectLang(_ text: String) -> String? {
    let r = NLLanguageRecognizer()
    r.processString(text)
    return r.dominantLanguage?.rawValue
}

func hasScript(_ s: String, _ ranges: [ClosedRange<UInt32>]) -> Bool {
    s.unicodeScalars.contains { sc in ranges.contains { $0.contains(sc.value) } }
}

/// Japanese, Chinese and Thai are written without spaces, so split them into words.
func segment(_ part: String, lang: String?) -> [String] {
    guard part.count > 3, hasScript(part, [0x3040...0x30FF, 0x4E00...0x9FFF, 0x0E00...0x0E7F]) else { return [part] }
    let tk = NLTokenizer(unit: .word)
    if let l = lang { tk.setLanguage(NLLanguage(rawValue: l)) }
    tk.string = part
    var out: [String] = []
    tk.enumerateTokens(in: part.startIndex..<part.endIndex) { r, _ in out.append(String(part[r])); return true }
    return out.isEmpty ? [part] : out
}

/// Latin-letter pronunciation for non-Latin scripts (Japanese, Korean, Chinese, Cyrillic, Arabic, Hindi...),
/// done on-device with macOS's own transcription. Returns nil for text that's already Latin.
func romanize(_ w: String, lang: String?) -> String? {
    guard w.unicodeScalars.contains(where: { $0.value > 0x24F && $0.properties.isAlphabetic }) else { return nil }
    var out = ""
    let cf = w as CFString
    let loc = Locale(identifier: lang ?? "en") as CFLocale
    if let tok = CFStringTokenizerCreate(kCFAllocatorDefault, cf, CFRangeMake(0, CFStringGetLength(cf)), kCFStringTokenizerUnitWordBoundary, loc) {
        while CFStringTokenizerAdvanceToNextToken(tok).rawValue != 0 {
            if let t = CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription) as? String {
                out += t
            } else {
                let r = CFStringTokenizerGetCurrentTokenRange(tok)
                out += (w as NSString).substring(with: NSRange(location: r.location, length: r.length))
            }
        }
    }
    var r = out.isEmpty ? w : out
    if let t = r.applyingTransform(.toLatin, reverse: false) { r = t }               // anything still non-Latin
    if let t = r.applyingTransform(.stripDiacritics, reverse: false) { r = t }
    r = r.trimmingCharacters(in: .whitespaces)
    return (r.isEmpty || r == w) ? nil : r
}

/// LRC ("[mm:ss.xx] text") -> lines. LRC only times whole lines, so each line's words are spread
/// across the time the line is sung, weighted by syllables (approximate, not true per-word timing).
func parseLRC(_ lrc: String) -> [LyricLine] {
    guard let re = try? NSRegularExpression(pattern: #"^\[(\d+):(\d+(?:\.\d+)?)\](.*)$"#) else { return [] }
    var entries: [(Double, String)] = []
    for raw in lrc.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
        let mm = Double(ns.substring(with: m.range(at: 1))) ?? 0
        let ss = Double(ns.substring(with: m.range(at: 2))) ?? 0
        var text = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
        text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        entries.append((mm * 60 + ss, text))
    }
    entries.sort { $0.0 < $1.0 }
    var out: [LyricLine] = []
    for (i, e) in entries.enumerated() where !e.1.isEmpty {
        let next = i + 1 < entries.count ? entries[i + 1].0 : e.0 + 6
        let gap = max(0.3, next - e.0)
        let lang = detectLang(e.1)
        var parts: [String] = []
        for chunk in e.1.split(separator: " ").map(String.init) { parts += segment(chunk, lang: lang) }
        if parts.isEmpty { continue }
        let roms = parts.map { romanize($0, lang: lang) }
        let sy = zip(parts, roms).map { syllables($1 ?? $0) }
        let totalSyl = sy.reduce(0, +)
        let sung = min(gap - 0.12, Double(totalSyl) * 0.5 + 1.0)          // fills the gap unless there's an instrumental break
        var weights: [Double] = []
        for (k, p) in parts.enumerated() {
            let pause = (p.hasSuffix(",") || p.hasSuffix(".") || p.hasSuffix("?") || p.hasSuffix("!")) ? 0.6 : 0
            weights.append(Double(sy[k]) + pause)
        }
        let total = weights.reduce(0, +)
        var t = e.0
        var words: [LyricWord] = []
        for (k, p) in parts.enumerated() {
            let w = weights[k] / total * sung
            words.append(LyricWord(text: p, start: t, end: t + w, rom: roms[k])); t += w
        }
        out.append(LyricLine(start: e.0, words: words))
    }
    return out
}

func num(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0 }

func cleanTitle(_ s: String) -> String {
    var t = s
    if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
    t = t.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
    return t.trimmingCharacters(in: .whitespaces)
}

final class NowPlaying {
    static let shared = NowPlaying()
    private(set) var title = "", artist = "", album = ""
    private(set) var playing = false
    private(set) var lines: [LyricLine] = []
    private(set) var state = "idle"                // idle | loading | ready | none
    private var app = "", key = ""
    private var basePos = 0.0, baseTime = 0.0, duration = 0.0
    private let q = DispatchQueue(label: "halo.nowplaying")
    private var scripts: [String: NSAppleScript] = [:]      // touched on q only
    private var timer: Timer?
    private var busy = false
    var onTrack: (() -> Void)?

    func position(_ now: Double) -> Double {
        (playing ? basePos + (now - baseTime) : basePos)
    }

    func start() {
        guard timer == nil else { return }
        poll()
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in self.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }

    func poll() {
        if busy { return }
        busy = true
        let last = app
        q.async {
            let order = last == "Music" ? ["Music", "Spotify"] : ["Spotify", "Music"]
            let bundles = ["Spotify": "com.spotify.client", "Music": "com.apple.Music"]
            var best: (String, [String])?
            let t0 = Date().timeIntervalSinceReferenceDate
            for name in order {
                guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundles[name]!).isEmpty,
                      let p = self.query(name) else { continue }
                if p[0].lowercased().contains("playing") { best = (name, p); break }
                if best == nil { best = (name, p) }
            }
            let mid = (t0 + Date().timeIntervalSinceReferenceDate) / 2      // the position was read about half the latency ago
            let found = best
            DispatchQueue.main.async {
                self.busy = false
                guard let (name, p) = found else { self.playing = false; return }
                self.app = name
                let isPlaying = p[0].lowercased().contains("playing")
                let pos = num(p[1])
                let k = "\(p[2])|\(p[3])"
                let predicted = self.playing ? self.basePos + (mid - self.baseTime) : self.basePos
                let err = pos - predicted
                if k != self.key || !(self.playing && isPlaying) || abs(err) > 0.35 {
                    self.basePos = pos                                       // seek / pause / new track: snap
                } else {
                    self.basePos = predicted + 0.4 * err                     // otherwise ease toward the real position, no jumps
                }
                self.baseTime = mid
                self.playing = isPlaying
                if k != self.key, !p[2].isEmpty {
                    self.key = k; self.title = p[2]; self.artist = p[3]; self.album = p[4]; self.duration = num(p[5])
                    self.lines = []; self.state = "loading"
                    self.onTrack?()
                    self.fetchLyrics(k)
                }
            }
        }
    }

    private func query(_ name: String) -> [String]? {
        let script: NSAppleScript
        if let cached = scripts[name] { script = cached } else {
            let dur = name == "Spotify" ? "(duration of current track) / 1000" : "duration of current track"
            let src = """
            tell application "\(name)"
              if player state is stopped then return "stopped"
              return (player state as string) & "~~~" & (player position as string) & "~~~" & (name of current track) & "~~~" & (artist of current track) & "~~~" & (album of current track) & "~~~" & ((\(dur)) as string)
            end tell
            """
            guard let made = NSAppleScript(source: src) else { return nil }
            scripts[name] = made; script = made
        }
        var err: NSDictionary?
        let out = script.executeAndReturnError(&err).stringValue
        guard err == nil, let o = out else { return nil }
        var parts = o.components(separatedBy: "~~~")
        while parts.count < 6 { parts.append("") }
        return parts
    }

    private func request(_ path: String, _ items: [URLQueryItem], _ done: @escaping (Any?) -> Void) {
        guard var c = URLComponents(string: "https://lrclib.net/api/" + path) else { done(nil); return }
        c.queryItems = items
        guard let url = c.url else { done(nil); return }
        var req = URLRequest(url: url)
        req.setValue("Halo/2.0 (personal menu bar app)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let data = data, (resp as? HTTPURLResponse)?.statusCode == 200 else { done(nil); return }
            done(try? JSONSerialization.jsonObject(with: data))
        }.resume()
    }

    private func fetchLyrics(_ k: String) {
        let t = title, a = artist, al = album, d = duration
        let ct = cleanTitle(t).lowercased(), first = firstArtist(a)
        // among search results, take the recording whose length matches this track and whose title fits
        func pick(_ arr: [[String: Any]], requireArtist: Bool) -> String? {
            let cands = arr.filter { ($0["syncedLyrics"] as? String)?.isEmpty == false }.filter { item in
                let name = (item["trackName"] as? String ?? "").lowercased()
                let titleOK = name.contains(ct) || ct.contains(name)
                let artistOK = !requireArtist || (item["artistName"] as? String ?? "").lowercased().contains(first.lowercased())
                return titleOK && artistOK
            }
            let best = cands.min { abs(($0["duration"] as? Double ?? 0) - d) < abs(($1["duration"] as? Double ?? 0) - d) }
            if let b = best, abs((b["duration"] as? Double ?? 0) - d) <= 12 { return b["syncedLyrics"] as? String }
            return nil
        }
        request("get", [URLQueryItem(name: "track_name", value: t), URLQueryItem(name: "artist_name", value: a),
                        URLQueryItem(name: "album_name", value: al), URLQueryItem(name: "duration", value: String(Int(d.rounded())))]) { obj in
            if let o = obj as? [String: Any], let lrc = o["syncedLyrics"] as? String, !lrc.isEmpty { self.finish(k, lrc); return }
            self.request("search", [URLQueryItem(name: "q", value: "\(ct) \(first)")]) { obj in
                if let arr = obj as? [[String: Any]], let lrc = pick(arr, requireArtist: false) { self.finish(k, lrc); return }
                self.request("search", [URLQueryItem(name: "track_name", value: ct)]) { obj in
                    if let arr = obj as? [[String: Any]], let lrc = pick(arr, requireArtist: true) { self.finish(k, lrc); return }
                    // last resort: unsynced lyrics, spread evenly over the song (timing is only a rough guess)
                    self.request("search", [URLQueryItem(name: "q", value: "\(ct) \(first)")]) { obj in
                        if let arr = obj as? [[String: Any]],
                           let plain = arr.compactMap({ $0["plainLyrics"] as? String }).first(where: { !$0.isEmpty }) {
                            self.finish(k, NowPlaying.fakeLRC(plain, duration: d))
                        } else { self.finish(k, nil) }
                    }
                }
            }
        }
    }

    static func fakeLRC(_ plain: String, duration: Double) -> String {
        let lines = plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty, duration > 10 else { return "" }
        let start = min(12.0, duration * 0.06), span = duration - start - min(15.0, duration * 0.08)
        var out = ""
        for (i, l) in lines.enumerated() {
            let t = start + span * Double(i) / Double(lines.count)
            out += String(format: "[%02d:%05.2f]", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) + l + "\n"
        }
        return out
    }

    private func finish(_ k: String, _ lrc: String?) {
        let parsed = lrc.map(parseLRC) ?? []
        DispatchQueue.main.async {
            guard k == self.key else { return }
            self.lines = parsed
            self.state = parsed.isEmpty ? "none" : "ready"
        }
    }
}

func firstArtist(_ s: String) -> String {
    var r = s
    for sep in [",", "&", ";", " feat", " ft.", " ft ", " x ", " and ", " with "] {
        if let rg = r.range(of: sep, options: .caseInsensitive) { r = String(r[..<rg.lowerBound]) }
    }
    return r.trimmingCharacters(in: .whitespaces)
}

// MARK: - Rain physics (CPU) + glass renderer (Metal)

/// A small droplet simulation: beads cling to the glass until they're heavy enough to slide, slide in stop-and-go runs,
/// hang up on letters, merge when they touch, shed tiny beads and leave a wet trail.
final class RainSim {
    struct Drop { var x, y, r, vy, seed, life, trail, shed, lx, ly: Double }
    struct Seg { var x0, y0, x1, y1, w: Float; var born: Double }
    var drops: [Drop] = []
    var segs: [Seg] = []
    let aspect: Double
    var mask: (Double, Double) -> Double = { _, _ in 0 }      // 0...1: how much of a word is at this spot
    private var spawnAcc = 0.0, beadAcc = 0.0, lastBurst = 0.0

    init(aspect: Double) {
        self.aspect = aspect
        for _ in 0..<260 { spawn(big: false) }
    }

    private func spawn(big: Bool) {
        let r = big ? Double.random(in: 0.007...0.016) : 0.0022 + 0.0085 * pow(Double.random(in: 0...1), 2.4)
        add(x: Double.random(in: 0...aspect), y: Double.random(in: 0...1), r: r)
    }
    private func add(x: Double, y: Double, r: Double, vy: Double = 0, life: Double? = nil) {
        drops.append(Drop(x: x, y: y, r: r, vy: vy, seed: Double.random(in: 0...1), life: life ?? Double.random(in: 0...20),
                          trail: 0, shed: 0, lx: x, ly: y))
    }
    /// A heavy drop that starts above the top edge and runs down the glass.
    private func spawnTop(_ stagger: Double) {
        add(x: Double.random(in: 0...aspect), y: -0.03 - stagger, r: Double.random(in: 0.0125...0.02), vy: 0.05, life: 0)
    }
    /// A tiny bead of condensation; it swells slowly instead of popping in.
    private func spawnBead() {
        add(x: Double.random(in: 0...aspect), y: Double.random(in: 0...1), r: 0.0022 + 0.0016 * Double.random(in: 0...1), life: 0)
    }

    func step(dt: Double, now: Double, density: Double, pulse: Double, speed: Double) {
        // a few heavy drops arrive from above the screen (a bit more when the song is faster or louder)
        spawnAcc += dt * (0.2 + 1.0 * density)
        while spawnAcc >= 1 { spawnAcc -= 1; spawnTop(Double.random(in: 0...0.05)) }
        if pulse > 0.8, now - lastBurst > 0.8, Double.random(in: 0...1) < 0.5 {      // and now and then one on a beat
            lastBurst = now
            spawnTop(Double.random(in: 0...0.2))
        }
        // condensation: keep a steady number of small beads on the glass; they form tiny and swell slowly
        var small = 0
        for d in drops where d.r < 0.006 { small += 1 }
        let want = 260 + Int(100 * density)
        if small < want { beadAcc += dt * 30 * Double(want - small) / Double(want) }
        while beadAcc >= 1 { beadAcc -= 1; spawnBead() }
        let G = 0.45 * speed
        var i = 0
        while i < drops.count {
            var d = drops[i]
            d.life += dt
            let m = mask(d.x, d.y)
            // how heavy a drop must be to slip: words make the glass "stickier", so drops hang on letters
            let crit = (0.0105 + 0.013 * m) * (0.85 + 0.3 * d.seed) * (1 + 0.35 * sin(now * (0.4 + d.seed) + d.seed * 31) * sin(now * 0.31 + d.seed * 12))
            if d.r > crit { d.vy += (G * (d.r / 0.012) - 6.0 * d.vy) * dt }
            else { d.vy *= exp(-14 * dt) }
            d.vy = min(d.vy, 0.35)
            let dy = d.vy * dt
            if dy > 1e-5 {
                d.y += dy
                d.x += cos(d.y * 55 + d.seed * 6.28) * dy * 0.07
                d.trail += dy; d.shed += dy
                if d.trail > 0.008 {
                    segs.append(Seg(x0: Float(d.lx), y0: Float(d.ly), x1: Float(d.x), y1: Float(d.y), w: Float(d.r * 0.38), born: now))
                    d.lx = d.x; d.ly = d.y; d.trail = 0
                }
                if d.shed > 0.04 + 0.03 * d.seed, d.r > 0.0075 {          // leaves a tiny bead behind
                    d.shed = 0
                    let rb = 0.0022 + 0.0018 * Double.random(in: 0...1)
                    d.r = max(0.006, (d.r * d.r - rb * rb).squareRoot())
                    add(x: d.x + Double.random(in: -0.003...0.003), y: d.y - d.r * 1.3, r: rb)
                }
            } else {
                d.lx = d.x; d.ly = d.y
                if d.r < 0.0045 + 0.007 * d.seed { d.r += dt * 0.00022 }      // still beads slowly swell
            }
            drops[i] = d
            i += 1
        }
        drops.removeAll { $0.y > 1.1 || $0.r < 0.0021 || ($0.r < 0.0045 && $0.vy < 0.002 && $0.life > 14 + 16 * $0.seed) }

        // touching drops merge (area is conserved); sorted by x so each drop only checks its neighbours
        let order = drops.indices.sorted { drops[$0].x < drops[$1].x }
        var dead = [Bool](repeating: false, count: drops.count)
        for ii in 0..<order.count {
            let a = order[ii]
            if dead[a] { continue }
            var jj = ii + 1
            while jj < order.count {
                let b = order[jj]
                if drops[b].x - drops[a].x > 0.07 { break }
                if !dead[b] {
                    let dx = drops[a].x - drops[b].x, dy = drops[a].y - drops[b].y
                    let rs = (drops[a].r + drops[b].r) * 0.7
                    if dx * dx + dy * dy < rs * rs {
                        let ma = drops[a].r * drops[a].r, mb = drops[b].r * drops[b].r, t = ma + mb
                        drops[a].x = (drops[a].x * ma + drops[b].x * mb) / t
                        drops[a].y = (drops[a].y * ma + drops[b].y * mb) / t
                        drops[a].vy = (drops[a].vy * ma + drops[b].vy * mb) / t
                        drops[a].r = min(0.03, t.squareRoot())
                        dead[b] = true
                    }
                }
                jj += 1
            }
        }
        if dead.contains(true) {
            var kept: [Drop] = []
            kept.reserveCapacity(drops.count)
            for i in 0..<drops.count where !dead[i] { kept.append(drops[i]) }
            drops = kept
        }
        if drops.count > 800 { drops.removeFirst(drops.count - 800) }
        segs.removeAll { now - $0.born > 40 }
        if segs.count > 9000 { segs.removeFirst(segs.count - 9000) }
    }
}

struct GlassUniforms {
    var res = SIMD2<Float>(1, 1)
    var time: Float = 0
    var density: Float = 0.5
    var pulse: Float = 0
    var aspect: Float = 1.6
    var flip: Float = 0
    var level: Float = 0
    var bgTime: Float = 0
    var fog: Float = 0.35
    var pad = SIMD2<Float>(0, 0)
    var c0 = SIMD4<Float>(0.2, 0.3, 0.8, 1)
    var c1 = SIMD4<Float>(0.8, 0.3, 0.6, 1)
    var c2 = SIMD4<Float>(0.3, 0.8, 0.7, 1)
    var c3 = SIMD4<Float>(0.9, 0.6, 0.3, 1)
    var c4 = SIMD4<Float>(0.5, 0.3, 0.9, 1)
}

struct DropInst {
    var a = SIMD2<Float>(0, 0)
    var b = SIMD2<Float>(0, 0)
    var rr = SIMD2<Float>(0, 0)
    var kind: Float = 0
    var alpha: Float = 1
}

let glassSource = """
#include <metal_stdlib>
using namespace metal;

struct GU {
    float2 res;
    float time;
    float density;
    float pulse;
    float aspect;
    float flip;
    float level;
    float bgTime;
    float fog;
    float2 pad;
    float4 c0;
    float4 c1;
    float4 c2;
    float4 c3;
    float4 c4;
};
struct Inst { float2 a; float2 b; float2 rr; float kind; float alpha; };
struct VOut { float4 pos [[position]]; float2 uv; };
struct DOut { float4 pos [[position]]; float2 pp; float2 a; float2 b; float2 rr; float kind; float alpha; };

vertex VOut glassVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

float luma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
float hash21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

// The lyrics layer rendered by Core Animation. uv has its origin at the top-left.
float3 sceneAt(texture2d<float> sc, float2 uv, float flip) {
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    float2 q = float2(uv.x, flip > 0.5 ? 1.0 - uv.y : uv.y);
    return sc.sample(smp, q, level(0)).rgb;
}

// The pre-rendered night scene behind the glass.
float3 bgAt(texture2d<float> bgt, float2 uv) {
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    return bgt.sample(smp, uv, level(0)).rgb;
}

// A soft wash of the album's colours.
float3 meshBG(float2 uv, constant GU &u) {
    float t = u.bgTime;
    float2 p = float2(uv.x * u.aspect, uv.y);
    float4 cs[5] = { u.c0, u.c1, u.c2, u.c3, u.c4 };
    float3 acc = float3(0.0);
    float wsum = 0.0;
    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        float2 ctr = float2(u.aspect * (0.5 + 0.40 * sin(t * (0.11 + 0.037 * fi) + fi * 1.7)),
                            0.5 + 0.38 * cos(t * (0.09 + 0.041 * fi) + fi * 2.3));
        float d = length(p - ctr);
        float w = exp(-d * d * 2.4) + 0.0001;
        acc += cs[i].rgb * w;
        wsum += w;
    }
    float3 avg = acc / wsum;
    float near = clamp(wsum, 0.0, 1.0);
    return avg * (0.10 + 0.07 * u.level) * (0.30 + 0.70 * near);
}

// Out-of-focus city lights (bokeh): the camera is focused on the glass, so everything behind it is soft glowing discs.
// They take the album's colours and swell a little with the music.
float3 bokeh(float2 uv, constant GU &u) {
    float2 p = float2(uv.x * u.aspect, uv.y);
    float4 cs[5] = { u.c0, u.c1, u.c2, u.c3, u.c4 };
    float3 acc = float3(0.0);
    for (int lay = 0; lay < 2; lay++) {
        float cell = lay == 0 ? 0.085 : 0.17;
        float seed = float(lay) * 37.0;
        float2 id0 = floor(p / cell);
        for (int j = -1; j <= 1; j++) {
            for (int i = -1; i <= 1; i++) {
                float2 id = id0 + float2(float(i), float(j));
                float h = hash21(id + seed);
                float city = mix(0.12, 0.85, smoothstep(0.15, 0.75, (id.y + 0.5) * cell));
                if (h > city * (lay == 0 ? 0.75 : 0.45)) { continue; }
                float2 ctr = (id + float2(hash21(id + seed + 3.1), hash21(id + seed + 7.7))) * cell;
                float r = cell * (0.18 + 0.30 * hash21(id + seed + 11.3));
                float dist = length(p - ctr);
                float disc = 1.0 - smoothstep(r * 0.82, r, dist);
                float rim = smoothstep(r * 0.55, r * 0.95, dist) * disc;
                int ci = int(floor(hash21(id + seed + 19.9) * 5.0));
                float3 c = mix(cs[min(ci, 4)].rgb, float3(1.0, 0.85, 0.6), 0.35);
                float flick = 0.75 + 0.25 * sin(u.bgTime * (0.4 + hash21(id + 5.5)) + h * 40.0);
                float bright = (0.30 + 0.45 * hash21(id + seed + 23.1)) * flick * (0.7 + 0.5 * u.level + 0.3 * u.pulse);
                acc += c * (disc * 0.55 + rim * 0.35) * bright;
            }
        }
    }
    return acc;
}

// Pass 0 (half resolution, it's all soft anyway): the night scene.
fragment float4 bgFragment(VOut in [[stage_in]], constant GU &u [[buffer(0)]]) {
    float2 uv = in.uv;
    float3 sky = float3(0.010, 0.020, 0.042) * (1.0 - 0.5 * uv.y);
    float3 c = sky + meshBG(uv, u) + bokeh(uv, u);
    return float4(c, 1.0);
}

// Lyrics on the glass over the night scene.
float3 world(texture2d<float> sc, texture2d<float> bgt, float2 uv, constant GU &u) {
    float3 s = sceneAt(sc, uv, u.flip);
    float m = clamp(luma(s) * 1.4, 0.0, 1.0);
    return bgAt(bgt, uv) * (1.0 - m) + s;
}

// The glass itself: lyrics stay sharp near the middle and go soft toward the top and bottom, plus a fine mist of
// tiny droplets catching the light.
float3 frontGlass(texture2d<float> sc, texture2d<float> bgt, float2 uv, constant GU &u) {
    float rowBlur = smoothstep(0.10, 0.48, abs(uv.y - 0.5));
    float px = 0.8 + 7.0 * rowBlur;
    float3 s = sceneAt(sc, uv, u.flip);
    if (px > 1.6) {
        float ry = px / u.res.y;
        float rx = ry / u.aspect;
        s *= 0.12;
        for (int i = 0; i < 8; i++) {
            float ang = float(i) * 0.785398;
            float2 dir = float2(cos(ang) * rx, sin(ang) * ry);
            s += sceneAt(sc, uv + dir * 0.5, u.flip) * 0.055;
            s += sceneAt(sc, uv + dir, u.flip) * 0.055;
        }
    }
    float m = clamp(luma(s) * 1.4, 0.0, 1.0);
    float3 base = bgAt(bgt, uv) * (1.0 - m) + s;
    float g = hash21(floor(uv * u.res * 0.5));
    base += float3(0.9, 0.95, 1.0) * smoothstep(0.985, 1.0, g) * 0.10;
    return base;
}

// ---- pass 1: draw every drop and trail segment into a small "drop map" (normal in rg, size in b, coverage in a)

vertex DOut dropVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                       const device Inst *insts [[buffer(0)]], constant float &aspect [[buffer(1)]]) {
    Inst s = insts[iid];
    float2 c = float2((vid == 1 || vid == 4 || vid == 5) ? 1.0 : -1.0,
                      (vid == 2 || vid == 3 || vid == 5) ? 1.0 : -1.0);
    float2 p;
    if (s.kind < 0.5) {
        p = s.a + c * s.rr * 1.7;
    } else {
        float2 dir = s.b - s.a;
        float len = length(dir);
        dir = len > 0.000001 ? dir / len : float2(0.0, 1.0);
        float2 nrm = float2(-dir.y, dir.x);
        float w = s.rr.x * 1.3;
        float2 mid = 0.5 * (s.a + s.b);
        p = mid + dir * c.y * (0.5 * len + w) + nrm * c.x * w;
    }
    DOut o;
    o.pos = float4(p.x / aspect * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    o.pp = p;
    o.a = s.a;
    o.b = s.b;
    o.rr = s.rr;
    o.kind = s.kind;
    o.alpha = s.alpha;
    return o;
}

fragment float4 dropFragment(DOut in [[stage_in]]) {
    if (in.kind < 0.5) {
        float seed = in.b.x;                       // every drop gets its own random shape
        float tear = in.alpha;                     // 0 = round bead, 1 = a drop that is running
        float2 v = (in.pp - in.a) / in.rr;
        float up = clamp(-v.y, 0.0, 1.0);
        v.x = v.x / (1.0 - 0.38 * tear * up);      // running drops are narrower at the top and bulge at the bottom
        float ang = atan2(v.y, v.x);
        float wob = 1.0 + 0.07 * sin(3.0 * ang + seed * 6.283) + 0.045 * sin(5.0 * ang + seed * 17.0) + 0.03 * sin(2.0 * ang + seed * 9.0);
        float l = length(v) / wob;
        if (l >= 1.0) { discard_fragment(); }
        float cov = 1.0 - smoothstep(0.9, 1.0, l);
        float k = 0.88 + 0.12 * fract(seed * 7.0);
        return float4((v / wob) * k * 0.5 + 0.5, clamp(in.rr.x / 0.03, 0.02, 1.0), cov);
    }
    float2 ab = in.b - in.a;
    float len2 = max(dot(ab, ab), 0.000000001);
    float t = clamp(dot(in.pp - in.a, ab) / len2, 0.0, 1.0);
    float d = length(in.pp - (in.a + ab * t));
    float k = 1.0 - smoothstep(0.0, in.rr.x, d);
    return float4(0.5, 0.5, 0.0, k * in.alpha);
}

// ---- pass 2: the screen, seen through the glass

fragment float4 glassFragment(VOut in [[stage_in]], constant GU &u [[buffer(0)]],
                              texture2d<float> sc [[texture(0)]], texture2d<float> dm [[texture(1)]],
                              texture2d<float> bgt [[texture(2)]]) {
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float4 d = dm.sample(smp, uv, level(0));
    float cov = d.a;
    float3 col = frontGlass(sc, bgt, uv, u);
    if (cov > 0.004) {
        float dropAmt = smoothstep(0.0, 0.05, d.b);
        float wet = cov * (1.0 - dropAmt);
        if (wet > 0.03) {
            // a wet run catches the lights behind it and smears them into long vertical streaks
            float3 acc = float3(0.0);
            float wsum = 0.0;
            for (int k = -5; k <= 5; k++) {
                float w = 6.0 - abs(float(k));
                acc += world(sc, bgt, uv + float2(0.0, float(k) * 0.012), u) * w;
                wsum += w;
            }
            col = mix(col, acc / wsum, clamp(wet * 1.4, 0.0, 1.0));
        }
        // drops are lenses: a small, flipped, sharp copy of what's behind the glass
        float dc = cov * dropAmt;
        if (dc > 0.004) {
            float2 n = (d.rg - 0.5) * 2.0 / max(cov, 0.05);
            float l = min(length(n), 1.0);
            float rrEst = clamp(d.b / max(cov, 0.05), 0.02, 1.0) * 0.03;
            float2 ofs = -n * rrEst * 2.8;
            float3 inner = world(sc, bgt, uv + float2(ofs.x / u.aspect, ofs.y), u) * 1.12;
            float3 nn = float3(n, sqrt(max(0.0, 1.0 - l * l)));
            float3 L1 = normalize(float3(-0.5, -0.65, 0.58));
            float2 dir = n / max(l, 0.0001);
            float rim = smoothstep(0.45, 0.92, l);
            float lit = max(dot(dir, normalize(float2(-0.5, -0.65))), 0.0);
            float edge = smoothstep(0.76, 0.90, l) * (1.0 - smoothstep(0.90, 0.99, l));
            float spec = pow(max(dot(nn, L1), 0.0), 55.0);
            float caus = smoothstep(0.30, 0.75, l) * (1.0 - smoothstep(0.75, 0.95, l)) * max(dot(dir, normalize(float2(0.5, 0.65))), 0.0);
            float tiny = 1.0 - clamp(rrEst / 0.012, 0.0, 1.0);
            float3 tint = u.c0.rgb * 0.5 + 0.5;
            inner = inner * (1.0 - rim * 0.72);
            inner += float3(edge * lit * lit * 0.5);
            inner += float3(spec * (1.2 + 1.2 * tiny) * (1.0 + 0.8 * u.pulse));
            inner += mix(float3(1.0), tint, 0.4) * (caus * 0.6);
            col = mix(col, inner, dc);
        }
    }
    return float4(clamp(col, 0.0, 1.0), 1.0);
}
"""

final class GlassView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var dropPipe: MTLRenderPipelineState?
    private var instBuf: MTLBuffer?
    private var sceneTex: MTLTexture?
    private var dropTex: MTLTexture?
    private var bgPipe: MTLRenderPipelineState?
    private var bgTex: MTLTexture?
    private var renderer: CARenderer?
    private var unified = false
    private var texFlipped = false
    private var aspectD = 1.6
    private var scratch = [UInt8](repeating: 0, count: 4)
    private let sim: RainSim
    private let maxInst = 24000
    var u = GlassUniforms()
    var dropCount: Int { sim.drops.count }
    private var host: CALayer?
    static var failReason = ""

    /// Renders `scene` (Core Animation layers) into a texture every frame, simulates raindrops on top of it,
    /// and draws the result through the drops.
    init?(size: CGSize, scale: CGFloat, scene: CALayer) {
        sim = RainSim(aspect: Double(size.width / size.height))
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else {
            GlassView.failReason = "no Metal device"; return nil
        }
        let lib: MTLLibrary
        do { lib = try dev.makeLibrary(source: glassSource, options: nil) }
        catch {
            NSLog("Halo glass shader failed to compile: \(error)")
            GlassView.failReason = "shader: " + String(String(describing: error).prefix(260)); return nil
        }
        guard let vf = lib.makeFunction(name: "glassVertex"), let ff = lib.makeFunction(name: "glassFragment"),
              let dvf = lib.makeFunction(name: "dropVertex"), let dff = lib.makeFunction(name: "dropFragment"),
              let bff = lib.makeFunction(name: "bgFragment") else {
            GlassView.failReason = "shader functions missing"; return nil
        }
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = vf; pd.fragmentFunction = ff
        pd.colorAttachments[0].pixelFormat = .bgra8Unorm
        let dpd = MTLRenderPipelineDescriptor()
        dpd.vertexFunction = dvf; dpd.fragmentFunction = dff
        dpd.colorAttachments[0].pixelFormat = .rgba8Unorm
        dpd.colorAttachments[0].isBlendingEnabled = true
        dpd.colorAttachments[0].rgbBlendOperation = .add
        dpd.colorAttachments[0].alphaBlendOperation = .add
        dpd.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        dpd.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        dpd.colorAttachments[0].sourceAlphaBlendFactor = .one
        dpd.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let bpd = MTLRenderPipelineDescriptor()
        bpd.vertexFunction = vf; bpd.fragmentFunction = bff
        bpd.colorAttachments[0].pixelFormat = .rgba16Float
        let ps: MTLRenderPipelineState, dps: MTLRenderPipelineState, bps: MTLRenderPipelineState
        do { ps = try dev.makeRenderPipelineState(descriptor: pd); dps = try dev.makeRenderPipelineState(descriptor: dpd)
             bps = try dev.makeRenderPipelineState(descriptor: bpd) }
        catch { GlassView.failReason = "pipeline: " + String(String(describing: error).prefix(200)); return nil }
        let pw = Int(size.width * scale), ph = Int(size.height * scale)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = dev.hasUnifiedMemory ? .shared : .private
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
        dd.usage = [.renderTarget, .shaderRead]
        dd.storageMode = .private
        let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, pw / 2), height: max(1, ph / 2), mipmapped: false)
        bd.usage = [.renderTarget, .shaderRead]
        bd.storageMode = .private
        guard let tex = dev.makeTexture(descriptor: td), let dtex = dev.makeTexture(descriptor: dd), let btex = dev.makeTexture(descriptor: bd),
              let buf = dev.makeBuffer(length: maxInst * MemoryLayout<DropInst>.stride, options: .storageModeShared) else {
            GlassView.failReason = "could not allocate textures"; return nil
        }
        var flip: Float = 0
        if dev.hasUnifiedMemory {
            guard let f = GlassView.calibrate(tex: tex, size: size, scale: scale) else {
                NSLog("Halo: Core Animation texture rendering not available: \(GlassView.failReason)"); return nil
            }
            flip = f
        }
        queue = q; pipeline = ps; dropPipe = dps; bgPipe = bps; instBuf = buf; sceneTex = tex; dropTex = dtex; bgTex = btex
        super.init(frame: CGRect(origin: .zero, size: size), device: dev)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        autoResizeDrawable = false
        drawableSize = CGSize(width: size.width * scale, height: size.height * scale)
        isPaused = true
        enableSetNeedsDisplay = false
        delegate = self
        unified = dev.hasUnifiedMemory
        texFlipped = flip > 0.5
        aspectD = Double(size.width / size.height)
        u.res = SIMD2<Float>(Float(pw), Float(ph))
        u.aspect = Float(aspectD); u.flip = flip
        let h = CALayer()
        h.anchorPoint = .zero; h.position = .zero
        h.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        h.backgroundColor = CGColor(gray: 0, alpha: 1)
        scene.anchorPoint = .zero; scene.position = .zero
        scene.bounds = CGRect(origin: .zero, size: size)
        scene.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        h.addSublayer(scene)
        host = h
        let r = CARenderer(mtlTexture: tex, options: nil)
        r.layer = h
        r.bounds = h.bounds
        renderer = r
        sim.mask = { [weak self] x, y in self?.textMask(x, y) ?? 0 }
    }
    required init(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Is there lyric text at this spot? Reads one pixel of last frame's scene (shared memory, so it's cheap).
    private func textMask(_ x: Double, _ y: Double) -> Double {
        guard unified, let tex = sceneTex else { return 0 }
        let ix = Int(x / aspectD * Double(tex.width)), rowRaw = Int(y * Double(tex.height))
        guard ix >= 0, ix < tex.width, rowRaw >= 0, rowRaw < tex.height else { return 0 }
        let iy = texFlipped ? tex.height - 1 - rowRaw : rowRaw
        scratch.withUnsafeMutableBytes {
            tex.getBytes($0.baseAddress!, bytesPerRow: 4, from: MTLRegionMake2D(ix, iy, 1, 1), mipmapLevel: 0)
        }
        let l = (0.114 * Double(scratch[0]) + 0.587 * Double(scratch[1]) + 0.299 * Double(scratch[2])) / 255
        return min(1, max(0, (l - 0.30) / 0.25))
    }

    func stepSim(dt: Double, density: Double, pulse: Double, speed: Double) {
        sim.step(dt: dt, now: CACurrentMediaTime(), density: density, pulse: pulse, speed: speed)
    }

    /// Draws a marker in the top-left corner and measures where and how big it lands in the texture. This tells us
    /// whether Core Animation rendering works at all, whether the picture comes out upside down, and at what scale.
    /// Returns 0 / 1 for flip, nil for failure (with the reason in `failReason`).
    private static func calibrate(tex: MTLTexture, size: CGSize, scale: CGFloat) -> Float? {
        let pw = tex.width, ph = tex.height
        let content = CALayer()
        content.anchorPoint = .zero; content.position = .zero
        content.bounds = CGRect(origin: .zero, size: size)
        content.backgroundColor = CGColor(gray: 0, alpha: 1)
        content.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        let mark = CALayer()
        mark.frame = CGRect(x: 0, y: size.height - 24, width: 24, height: 24)
        mark.backgroundColor = CGColor(gray: 1, alpha: 1)
        content.addSublayer(mark)
        let host = CALayer()
        host.anchorPoint = .zero; host.position = .zero
        host.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        host.backgroundColor = CGColor(gray: 0, alpha: 1)
        host.addSublayer(content)
        let r = CARenderer(mtlTexture: tex, options: nil)
        r.layer = host
        r.bounds = host.bounds
        CATransaction.flush()

        func lit(_ x: Int, _ y: Int) -> Bool {
            var p = [UInt8](repeating: 0, count: 4)
            tex.getBytes(&p, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            return p[0] > 160 && p[1] > 160 && p[2] > 160
        }
        /// bounding box of bright pixels in a 160px-wide band of rows
        func box(rows: Range<Int>) -> (Int, Int, Int, Int)? {
            let bw = min(160, pw)
            var buf = [UInt8](repeating: 0, count: bw * rows.count * 4)
            tex.getBytes(&buf, bytesPerRow: bw * 4, from: MTLRegionMake2D(0, rows.lowerBound, bw, rows.count), mipmapLevel: 0)
            var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
            for y in 0..<rows.count {
                for x in 0..<bw {
                    let o = (y * bw + x) * 4
                    if buf[o] > 160 && buf[o + 1] > 160 && buf[o + 2] > 160 {
                        x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                    }
                }
            }
            return x1 >= 0 ? (x0, x1, y0 + rows.lowerBound, y1 + rows.lowerBound) : nil
        }

        let want = Int(24 * scale)
        for _ in 0..<40 {
            r.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            r.addUpdate(r.bounds)
            r.render()
            r.endFrame()
            Thread.sleep(forTimeInterval: 0.02)
            guard lit(2, 2) || lit(2, ph - 3) || lit(want / 2, want / 2) || lit(want / 2, ph - 1 - want / 2) else { continue }
            let top = box(rows: 0..<min(160, ph)), bottom = box(rows: max(0, ph - 160)..<ph)
            let found: (Int, Int, Int, Int)?, flip: Float
            if let t = top { found = t; flip = 0 } else { found = bottom; flip = 1 }
            guard let b = found else { continue }
            let w = b.1 - b.0 + 1, h = b.3 - b.2 + 1
            if abs(w - want) <= 4 && abs(h - want) <= 4 { return flip }
            failReason = "texture check: marker came out \(w)x\(h)px, expected \(want)x\(want)"
            return nil
        }
        failReason = "Core Animation drew nothing into the texture"
        return nil
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let ps = pipeline, let dps = dropPipe, let bps = bgPipe, let q = queue, let tex = sceneTex, let dtex = dropTex,
              let btex = bgTex, let rend = renderer, let ib = instBuf else { return }
        rend.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        rend.addUpdate(rend.bounds)
        rend.render()
        rend.endFrame()

        // gather drops + wet trails for the GPU
        let now = CACurrentMediaTime()
        let ptr = ib.contents().bindMemory(to: DropInst.self, capacity: maxInst)
        var n = 0
        for s in sim.segs where n < maxInst - 600 {
            let age = now - s.born
            ptr[n] = DropInst(a: SIMD2<Float>(s.x0, s.y0), b: SIMD2<Float>(s.x1, s.y1), rr: SIMD2<Float>(s.w, s.w),
                              kind: 1, alpha: Float(max(0, 1 - age / 40) * 0.8))
            n += 1
        }
        for d in sim.drops where n < maxInst {
            let stretch = 1.05 + min(0.35, d.vy * 2)
            ptr[n] = DropInst(a: SIMD2<Float>(Float(d.x), Float(d.y)), b: SIMD2<Float>(Float(d.seed), 0),
                              rr: SIMD2<Float>(Float(d.r * 0.95), Float(d.r * stretch)), kind: 0,
                              alpha: Float(min(1, d.vy * 10)))
            n += 1
        }

        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = q.makeCommandBuffer() else { return }

        let bpass = MTLRenderPassDescriptor()
        bpass.colorAttachments[0].texture = btex
        bpass.colorAttachments[0].loadAction = .dontCare
        bpass.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: bpass) {
            enc.setRenderPipelineState(bps)
            var bu = u
            enc.setFragmentBytes(&bu, length: MemoryLayout<GlassUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        let dpass = MTLRenderPassDescriptor()
        dpass.colorAttachments[0].texture = dtex
        dpass.colorAttachments[0].loadAction = .clear
        dpass.colorAttachments[0].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0, alpha: 0)
        dpass.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: dpass) {
            enc.setRenderPipelineState(dps)
            if n > 0 {
                enc.setVertexBuffer(ib, offset: 0, index: 0)
                var asp = Float(aspectD)
                enc.setVertexBytes(&asp, length: MemoryLayout<Float>.size, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: n)
            }
            enc.endEncoding()
        }
        if let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setRenderPipelineState(ps)
            var uu = u
            enc.setFragmentBytes(&uu, length: MemoryLayout<GlassUniforms>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.setFragmentTexture(dtex, index: 1)
            enc.setFragmentTexture(btex, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        cb.present(drawable)
        cb.commit()
    }
}

let symbolMap: [String: String] = [
    "love": "heart.fill", "heart": "heart.fill", "hearts": "heart.fill", "kiss": "heart.fill", "lover": "heart.fill",
    "broken": "heart.slash.fill", "fire": "flame.fill", "burn": "flame.fill", "burning": "flame.fill", "flame": "flame.fill", "hot": "flame.fill",
    "night": "moon.stars.fill", "moon": "moon.stars.fill", "midnight": "moon.stars.fill", "dark": "moon.stars.fill", "tonight": "moon.stars.fill",
    "sun": "sun.max.fill", "sunshine": "sun.max.fill", "morning": "sun.max.fill", "summer": "sun.max.fill", "day": "sun.max.fill",
    "rain": "cloud.rain.fill", "raining": "cloud.rain.fill", "storm": "cloud.bolt.fill", "thunder": "cloud.bolt.fill", "lightning": "bolt.fill",
    "star": "star.fill", "stars": "star.fill", "shine": "sparkles", "shining": "sparkles", "glow": "sparkles", "magic": "sparkles",
    "money": "dollarsign.circle.fill", "cash": "dollarsign.circle.fill", "dollar": "dollarsign.circle.fill", "rich": "dollarsign.circle.fill", "paid": "dollarsign.circle.fill",
    "sky": "cloud.fill", "cloud": "cloud.fill", "clouds": "cloud.fill", "ocean": "water.waves", "sea": "water.waves", "water": "drop.fill", "tears": "drop.fill", "cry": "drop.fill",
    "wind": "wind", "snow": "snowflake", "cold": "snowflake", "ice": "snowflake", "winter": "snowflake",
    "eyes": "eye.fill", "eye": "eye.fill", "see": "eye.fill", "look": "eye.fill", "watch": "eye.fill",
    "song": "music.note", "music": "music.note", "sing": "music.note", "sound": "music.note", "listen": "headphones", "radio": "music.note",
    "run": "figure.run", "running": "figure.run", "walk": "figure.walk", "walking": "figure.walk", "dance": "figure.dance", "dancing": "figure.dance",
    "phone": "phone.fill", "call": "phone.fill", "time": "clock.fill", "clock": "clock.fill", "late": "clock.fill", "hours": "clock.fill",
    "home": "house.fill", "house": "house.fill", "car": "car.fill", "drive": "car.fill", "driving": "car.fill", "ride": "car.fill", "road": "car.fill",
    "lock": "lock.fill", "key": "key.fill", "keys": "key.fill", "light": "lightbulb.fill", "lights": "lightbulb.fill",
    "free": "bird.fill", "fly": "airplane", "flying": "airplane", "wings": "airplane", "high": "airplane",
    "smile": "face.smiling.fill", "happy": "face.smiling.fill", "laugh": "face.smiling.fill",
    "gold": "trophy.fill", "win": "trophy.fill", "crown": "trophy.fill", "king": "trophy.fill", "queen": "trophy.fill",
    "world": "globe", "earth": "globe", "mic": "mic.fill", "bell": "bell.fill", "gift": "gift.fill", "camera": "camera.fill",
    "sleep": "bed.double.fill", "dream": "bed.double.fill", "dreams": "bed.double.fill", "coffee": "cup.and.saucer.fill",
    "hand": "hand.raised.fill", "hands": "hand.raised.fill", "flower": "leaf.fill", "flowers": "leaf.fill", "green": "leaf.fill", "tree": "leaf.fill"
]

final class WordBuild {
    let container = CALayer()
    let text = CATextLayer()
    var sym: CALayer?
    var cap: CATextLayer?
    var lit: CGFloat = 0
    var size = CGSize.zero
}

final class LineBuild {
    let container = CALayer()
    var words: [CATextLayer] = []
    var cap: CATextLayer?
    var lit: CGFloat = 0
    var size = CGSize.zero
}

func lyricFont(_ size: CGFloat) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: .bold)      // SF Pro, like Apple Music lyrics
}

private struct FlatWord { let text: String; let start: Double; let end: Double; let u: Double; let sym: String?; let rom: String? }

final class FullscreenView: NSView {
    private let scale: CGFloat
    private let fs: CGFloat
    private let sceneRoot = CALayer()
    private let bg = CAGradientLayer()
    private let far = CAEmitterLayer(), near = CAEmitterLayer(), splash = CAEmitterLayer()   // fallback rain if Metal is unavailable
    private var glass: GlassView?
    private var rainT: Float = 0, bgT: Float = 0
    private var lastNow = 0.0
    private let lyricRoot = CALayer()
    private let titleL = CATextLayer(), artistL = CATextLayer(), noteL = CATextLayer()
    private let hintL = CATextLayer(), bpmL = CATextLayer()
    private var built: [Int: LineBuild] = [:]
    private var wordBuilds: [Int: WordBuild] = [:]
    private var flat: [FlatWord] = []
    private var symCache: [String: CGImage] = [:]
    private var builtKey = ""
    private var pos = 0.0, upos = 0.0
    private var titleAlpha: CGFloat = 1
    private var frameN = 0
    private var tint: RGB = (1, 1, 1)
    private var shownBPM = -1
    private let born = Date().timeIntervalSinceReferenceDate

    init(frame: NSRect, scale: CGFloat) {
        self.scale = scale
        self.fs = min(frame.height * 0.085, frame.width * 0.058)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
        let w = frame.width, h = frame.height

        // everything the viewer reads (lyrics, titles) lives in sceneRoot; the glass shader draws it through the rain
        sceneRoot.frame = bounds
        sceneRoot.backgroundColor = CGColor(gray: 0, alpha: 1)
        bg.frame = bounds; bg.type = .radial
        bg.startPoint = CGPoint(x: 0.5, y: 0.5); bg.endPoint = CGPoint(x: 1, y: 1)
        sceneRoot.addSublayer(bg)
        lyricRoot.frame = bounds
        sceneRoot.addSublayer(lyricRoot)

        style(titleL, lyricFont(fs * 0.9), fs * 0.9, .center, CGRect(x: w * 0.1, y: h / 2 - fs * 0.1, width: w * 0.8, height: fs * 2.6))
        style(artistL, NSFont.systemFont(ofSize: fs * 0.42, weight: .semibold), fs * 0.42, .center, CGRect(x: w * 0.1, y: h / 2 - fs * 0.85, width: w * 0.8, height: fs))
        style(noteL, NSFont.systemFont(ofSize: 16, weight: .medium), 16, .center, CGRect(x: w * 0.1, y: h / 2 - fs * 1.5, width: w * 0.8, height: 28))
        style(hintL, NSFont.systemFont(ofSize: 14, weight: .medium), 14, .center, CGRect(x: w * 0.3, y: 26, width: w * 0.4, height: 22))
        style(bpmL, NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium), 13, .right, CGRect(x: w - 760, y: 18, width: 730, height: 90))
        hintL.string = "Press Esc to exit full screen"
        for l in [titleL, artistL, noteL, hintL, bpmL] { sceneRoot.addSublayer(l) }
        bpmL.opacity = 0.35

        if let g = GlassView(size: bounds.size, scale: scale, scene: sceneRoot) {
            glass = g
            bg.isHidden = true
            addSubview(g)
        } else {
            // no Metal / no texture rendering: show the scene directly with simple particle rain on top
            layer?.addSublayer(sceneRoot)
            bpmL.opacity = 0.9
            for (e, yoff) in [(far, CGFloat(30)), (near, CGFloat(60))] {
                e.emitterShape = .line
                e.emitterPosition = CGPoint(x: w / 2, y: h + yoff)
                e.emitterSize = CGSize(width: w * 1.2, height: 1)
                e.renderMode = .unordered
                layer?.addSublayer(e)
            }
            splash.emitterShape = .rectangle
            splash.emitterPosition = CGPoint(x: w / 2, y: h / 2)
            splash.emitterSize = CGSize(width: w * 0.5, height: fs)
            splash.renderMode = .additive
            layer?.addSublayer(splash)
            setCells(tint)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func style(_ l: CATextLayer, _ font: NSFont, _ size: CGFloat, _ align: CATextLayerAlignmentMode, _ frame: CGRect) {
        l.font = font; l.fontSize = size; l.alignmentMode = align
        l.contentsScale = scale; l.frame = frame
        l.foregroundColor = CGColor(gray: 1, alpha: 1)
        l.isWrapped = true; l.truncationMode = .end
    }

    func update(_ f: FrameData) {
        apply(f)
        glass?.draw()          // after the layer changes are committed, so the texture shows this frame
    }

    private func apply(_ f: FrameData) {
        frameN += 1
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit(); CATransaction.flush() }

        let hi = f.color(0, 0.5), sec = f.color(0.5, 0.5)
        let bpm = f.bpm > 0 ? f.bpm : 100
        let pulse = exp(-f.beatPhase * 5)
        let e = min(1, f.energy * 1.6)
        let tempo = min(1, max(0, (bpm - 60) / 120))
        let dt = lastNow == 0 ? 1.0 / 60 : min(0.1, f.now - lastNow)
        lastNow = f.now

        if let g = glass {
            // rain speed and amount follow the song's tempo; every beat makes it surge
            bgT += Float(dt * (0.5 + 0.9 * e))
            g.u.bgTime = bgT
            g.u.pulse = Float(pulse)
            g.stepSim(dt: dt, density: min(1, 0.3 + 0.5 * tempo + 0.4 * e), pulse: pulse, speed: 0.6 + 0.6 * tempo + 0.2 * e)
            g.u.level = Float(f.level)
            g.u.fog = 0.75
            let cs = (0..<5).map { f.color(CGFloat($0) / 5, 0.5) }
            func v(_ c: RGB) -> SIMD4<Float> { SIMD4<Float>(Float(c.r), Float(c.g), Float(c.b), 1) }
            g.u.c0 = v(cs[0]); g.u.c1 = v(cs[1]); g.u.c2 = v(cs[2]); g.u.c3 = v(cs[3]); g.u.c4 = v(cs[4])
        } else {
            bg.frame = bounds
            bg.colors = [CGColor(red: hi.r, green: hi.g, blue: hi.b, alpha: CGFloat(0.16 + 0.18 * Double(f.level))),
                         CGColor(red: sec.r * 0.4, green: sec.g * 0.4, blue: sec.b * 0.4, alpha: 0.10),
                         CGColor(gray: 0, alpha: 0)]
            bg.locations = [0, 0.55, 1]
            let tt = mix(hi, (1, 1, 1), 0.5)
            let density = (0.35 + 0.65 * tempo) * (0.55 + 0.8 * e)
            far.birthRate = Float(density * (0.75 + 0.5 * pulse))
            near.birthRate = Float(density * (0.5 + 1.2 * pulse))
            far.velocity = Float(0.85 + 0.5 * tempo); near.velocity = Float(0.85 + 0.5 * tempo)
            splash.birthRate = Float(density * (0.25 + 2.2 * pulse))
            if frameN % 45 == 0, abs(tt.r - tint.r) + abs(tt.g - tint.g) + abs(tt.b - tint.b) > 0.25 { tint = tt; setCells(tt) }
        }

        let rb = Int(bpm.rounded())
        if frameN % 30 == 0 {
            bpmL.string = (f.bpm > 0 ? "\(rb) BPM" : "") + (glass.map { " \u{00B7} \($0.dropCount) drops" } ?? " \u{00B7} simple rain (\(GlassView.failReason))")
        }
        hintL.opacity = Float(max(0, min(0.6, (6 - (f.now - born)) / 2)))

        // lyrics
        let np = NowPlaying.shared
        let key = "\(np.title)|\(np.artist)|\(np.lines.count)|\(np.state)|\(S.symbols)|\(S.pronunciation)"
        if key != builtKey { builtKey = key; resetLyrics() }
        let t = np.position(f.now), lines = np.lines
        var cur = -1
        if np.state == "ready" { cur = lines.lastIndex(where: { $0.start <= t + 0.03 }) ?? -1 }

        let showTitle = np.state != "ready" || cur < 0
        titleAlpha += ((showTitle ? 1 : 0) - titleAlpha) * 0.08
        titleL.opacity = Float(titleAlpha)
        artistL.opacity = Float(titleAlpha * 0.7)
        noteL.opacity = Float(titleAlpha * 0.6)

        guard np.state == "ready", !lines.isEmpty else {
            built.values.forEach { $0.container.isHidden = true }
            wordBuilds.values.forEach { $0.container.isHidden = true }
            return
        }
        if S.wordStack {
            built.values.forEach { $0.container.isHidden = true }
            layoutWords(t, hi: hi, pulse: pulse)
        } else {
            wordBuilds.values.forEach { $0.container.isHidden = true }
            layoutLines(lines, cur: cur, t: t, hi: hi, pulse: pulse)
        }
    }

    // MARK: fallback particle rain

    private func streakImage() -> CGImage? {
        let pw = max(2, Int(2 * scale)), ph = Int(40 * scale)
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1)] as CFArray, locations: [0, 1]) else { return nil }
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(ph)), end: CGPoint(x: 0, y: 0), options: [])
        return ctx.makeImage()
    }

    private func dotImage() -> CGImage? {
        let p = Int(8 * scale)
        guard let ctx = CGContext(data: nil, width: p, height: p, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1]) else { return nil }
        let c = CGPoint(x: CGFloat(p) / 2, y: CGFloat(p) / 2)
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(p) / 2, options: [])
        return ctx.makeImage()
    }

    private func cell(_ image: CGImage?, rate: Float, speed: CGFloat, life: Float, size: CGFloat, alpha: CGFloat, tint t: RGB) -> CAEmitterCell {
        let c = CAEmitterCell()
        c.contents = image; c.contentsScale = scale
        c.birthRate = rate; c.lifetime = life
        c.velocity = speed; c.velocityRange = speed * 0.2
        c.emissionLongitude = -.pi / 2; c.emissionRange = 0.03
        c.scale = size; c.scaleRange = size * 0.4
        c.color = CGColor(red: t.r, green: t.g, blue: t.b, alpha: alpha)
        c.alphaRange = Float(alpha * 0.4)
        return c
    }

    private func setCells(_ t: RGB) {
        let h = bounds.height
        let streak = streakImage()
        far.emitterCells = [cell(streak, rate: 260, speed: 650, life: Float(h / 420), size: 0.55, alpha: 0.28, tint: t)]
        near.emitterCells = [cell(streak, rate: 70, speed: 1150, life: Float(h / 760), size: 1.0, alpha: 0.5, tint: t)]
        let d = cell(dotImage(), rate: 120, speed: 110, life: 0.45, size: 0.5, alpha: 0.9, tint: t)
        d.lifetimeRange = 0.2
        d.emissionLongitude = .pi / 2; d.emissionRange = .pi / 2.4
        d.yAcceleration = -520
        d.alphaSpeed = -2.0
        splash.emitterCells = [d]
    }

    // MARK: lyrics

    private func resetLyrics() {
        for (_, b) in built { b.container.removeFromSuperlayer() }
        for (_, b) in wordBuilds { b.container.removeFromSuperlayer() }
        built = [:]; wordBuilds = [:]; pos = 0; upos = 0
        let np = NowPlaying.shared
        flat = []
        var cursor = 0.0
        for line in np.lines {
            cursor += 0.55                                   // a little extra room between lines so phrases read as phrases
            for w in line.words {
                let key = w.text.lowercased().trimmingCharacters(in: .punctuationCharacters)
                let rom = S.pronunciation ? w.rom : nil
                let hf = rom != nil ? 1.5 : 1.0              // a word with a pronunciation line is taller
                flat.append(FlatWord(text: w.text, start: w.start, end: w.end, u: cursor + hf / 2,
                                     sym: S.symbols ? symbolMap[key] : nil, rom: rom))
                cursor += hf
            }
        }
        titleL.string = np.title.isEmpty ? "Halo" : np.title
        artistL.string = np.title.isEmpty ? "Play something in Music or Spotify" : np.artist
        noteL.string = np.state == "none" ? "No synced lyrics found for \u{201C}\(np.title)\u{201D} by \(np.artist)" : (np.state == "loading" ? "Finding lyrics\u{2026}" : "")
    }

    private func symbol(_ name: String) -> CGImage? {
        if let c = symCache[name] { return c }
        let cfg = NSImage.SymbolConfiguration(pointSize: fs * 0.8, weight: .bold)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
        let img = NSImage(size: base.size, flipped: false) { r in
            base.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        var rect = NSRect(origin: .zero, size: NSSize(width: base.size.width * scale, height: base.size.height * scale))
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        symCache[name] = cg
        return cg
    }

    private func ensureWord(_ i: Int) {
        if wordBuilds[i] != nil { return }
        let w = flat[i], b = WordBuild()
        let font = lyricFont(fs)
        let capFont = NSFont.systemFont(ofSize: fs * 0.36, weight: .semibold)
        let hasCap = w.rom != nil
        let rowH = hasCap ? fs * 1.62 : fs * 1.25
        let tw = (w.text as NSString).size(withAttributes: [.font: font]).width + 6
        let capW = hasCap ? (w.rom! as NSString).size(withAttributes: [.font: capFont]).width + 6 : 0
        let contentW = max(tw, capW)
        var x: CGFloat = 0
        if let name = w.sym, let img = symbol(name) {
            let sw = fs * 0.85
            let sl = CALayer()
            sl.contents = img; sl.contentsScale = scale; sl.contentsGravity = .resizeAspect
            sl.bounds = CGRect(x: 0, y: 0, width: sw, height: sw)
            sl.position = CGPoint(x: sw / 2, y: rowH / 2)
            b.container.addSublayer(sl); b.sym = sl
            x = sw + fs * 0.22
        }
        let t = b.text
        t.string = w.text; t.font = font; t.fontSize = fs
        t.contentsScale = scale; t.alignmentMode = .left
        t.bounds = CGRect(x: 0, y: 0, width: tw, height: fs * 1.25)
        t.position = CGPoint(x: x + contentW / 2, y: hasCap ? rowH - fs * 0.62 : rowH / 2)
        t.shadowOffset = .zero; t.shadowRadius = 22
        b.container.addSublayer(t)
        if hasCap, let rom = w.rom {
            let c = CATextLayer()
            c.string = rom; c.font = capFont; c.fontSize = fs * 0.36
            c.contentsScale = scale; c.alignmentMode = .center
            c.bounds = CGRect(x: 0, y: 0, width: capW, height: fs * 0.5)
            c.position = CGPoint(x: x + contentW / 2, y: fs * 0.22)
            c.foregroundColor = CGColor(gray: 1, alpha: 0.8)
            b.container.addSublayer(c); b.cap = c
        }
        b.size = CGSize(width: x + contentW, height: rowH)
        b.container.bounds = CGRect(origin: .zero, size: b.size)
        lyricRoot.addSublayer(b.container)
        wordBuilds[i] = b
    }

    private func ensureLine(_ i: Int, _ line: LyricLine) {
        if built[i] != nil { return }
        let b = LineBuild()
        let font = lyricFont(fs)
        let maxW = bounds.width * 0.78, space = fs * 0.3, rowH = fs * 1.22
        let widths = line.words.map { ($0.text as NSString).size(withAttributes: [.font: font]).width }
        var rows: [[(Int, CGFloat)]] = [[]]
        var rowW: [CGFloat] = [0]
        for (j, wd) in widths.enumerated() {
            var r = rows.count - 1
            if rowW[r] + (rows[r].isEmpty ? 0 : space) + wd > maxW, !rows[r].isEmpty {
                rows.append([]); rowW.append(0); r += 1
            }
            let x = rowW[r] + (rows[r].isEmpty ? 0 : space)
            rows[r].append((j, x)); rowW[r] = x + wd
        }
        var capText: String?
        if S.pronunciation, line.words.contains(where: { $0.rom != nil }) {
            capText = line.words.map { $0.rom ?? $0.text }.joined(separator: " ")
        }
        let capFont = NSFont.systemFont(ofSize: fs * 0.4, weight: .semibold)
        var capW: CGFloat = 0, capH: CGFloat = 0
        if let ct = capText {
            let natural = (ct as NSString).size(withAttributes: [.font: capFont]).width
            capW = min(maxW, natural + 6)
            capH = fs * 0.55 * CGFloat(max(1, Int(ceil(natural / maxW)))) + fs * 0.1
        }
        let W = max((rowW.max() ?? 1) + 8, capW), H = rowH * CGFloat(rows.count) + capH
        b.size = CGSize(width: W, height: H)
        b.container.bounds = CGRect(origin: .zero, size: b.size)
        for (r, row) in rows.enumerated() {
            let xOff = (W - rowW[r]) / 2
            for (j, x) in row {
                let tl = CATextLayer()
                tl.string = line.words[j].text
                tl.font = font; tl.fontSize = fs
                tl.contentsScale = scale; tl.alignmentMode = .left
                tl.bounds = CGRect(x: 0, y: 0, width: widths[j] + 4, height: rowH)
                tl.position = CGPoint(x: xOff + x + widths[j] / 2, y: H - (CGFloat(r) + 0.5) * rowH)
                tl.shadowOffset = .zero; tl.shadowRadius = 16
                b.container.addSublayer(tl); b.words.append(tl)
            }
        }
        if let ct = capText {
            let c = CATextLayer()
            c.string = ct; c.font = capFont; c.fontSize = fs * 0.4
            c.contentsScale = scale; c.alignmentMode = .center; c.isWrapped = true
            c.bounds = CGRect(x: 0, y: 0, width: capW, height: capH)
            c.position = CGPoint(x: W / 2, y: capH / 2)
            c.foregroundColor = CGColor(gray: 1, alpha: 0.8)
            b.container.addSublayer(c); b.cap = c
        }
        lyricRoot.addSublayer(b.container)
        built[i] = b
    }

    /// Word stack: one word per row, current word nearest the "glass", the rest curving away like a convex lens.
    private func layoutWords(_ t: Double, hi: RGB, pulse: Double) {
        let n = flat.count
        guard n > 0 else { return }
        let cur = flat.lastIndex(where: { $0.start <= t + 0.03 }) ?? -1
        let curI = max(0, cur)
        upos += (flat[curI].u - upos) * 0.16
        let R = bounds.height * 0.46, step = fs * 1.02
        let lo = max(0, curI - 8), top = min(n - 1, curI + 6)
        for i in lo...top { ensureWord(i) }

        for (i, b) in wordBuilds {
            if i < lo || i > top { b.container.isHidden = true; continue }
            b.container.isHidden = false
            let d = flat[i].u - upos
            let y = (d < 0 ? CGFloat(-1) : CGFloat(1)) * R * tanh(CGFloat(abs(d)) * step / R)
            let frac = min(1, abs(y) / R)
            let sc = max(0.3, 1 - 0.68 * pow(frac, 0.9))
            let isCur = i == cur

            let target: CGFloat = isCur ? 1 : 0
            b.lit += (target - b.lit) * (target > b.lit ? 0.35 : 0.08)
            var pop: CGFloat = 1
            if isCur {
                let w = flat[i]
                let p = min(1, max(0, (t - w.start) / max(0.1, w.end - w.start)))
                pop = 1 + 0.10 * CGFloat(sin(Double.pi * min(1, p * 1.6))) + 0.04 * CGFloat(pulse)
            }
            let tone: CGFloat = isCur ? 1 : (i < cur ? 0.78 : 0.5)
            b.container.position = CGPoint(x: bounds.midX, y: bounds.midY - y)
            b.container.transform = CATransform3DMakeScale(sc * pop, sc * pop, 1)
            b.container.opacity = Float(max(0, 1 - frac * 0.95) * tone)
            b.container.zPosition = CGFloat(100 - Int(abs(d) * 10))

            let c = mix((1, 1, 1), mix(hi, (1, 1, 1), 0.7), b.lit)
            b.text.foregroundColor = CGColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
            b.text.shadowColor = CGColor(red: hi.r, green: hi.g, blue: hi.b, alpha: 1)
            b.text.shadowOpacity = Float(b.lit) * Float(0.6 + 0.4 * pulse)
            b.sym?.opacity = Float(0.35 + 0.6 * b.lit)
            if let cap = b.cap {
                let cc = mix((1, 1, 1), hi, 0.6 * b.lit)
                cap.foregroundColor = CGColor(red: cc.r, green: cc.g, blue: cc.b, alpha: 0.85)
            }
        }
        if wordBuilds.count > 50 {
            for i in Array(wordBuilds.keys) where abs(i - curI) > 12 { wordBuilds[i]?.container.removeFromSuperlayer(); wordBuilds[i] = nil }
        }
    }

    /// Lyrics, line by line: the current line is lit, the others fade away from it.
    private func layoutLines(_ lines: [LyricLine], cur: Int, t: Double, hi: RGB, pulse: Double) {
        let n = lines.count
        pos += (Double(max(cur, 0)) - pos) * 0.1
        let f0 = max(0, min(n - 1, Int(floor(pos)))), f1 = min(n - 1, f0 + 1)
        let frac = CGFloat(pos - floor(pos))
        let lo = max(0, f0 - 4), top = min(n - 1, f1 + 4)
        for i in lo...top { ensureLine(i, lines[i]) }

        let gap = fs * 0.4, lens = bounds.height * 0.42
        func h(_ i: Int) -> CGFloat { built[i]?.size.height ?? fs * 1.22 }
        func off(_ i: Int, from ref: Int) -> CGFloat {
            if i == ref { return 0 }
            var d = h(ref) / 2 + gap + h(i) / 2
            if i > ref { for k in (ref + 1)..<i { d += h(k) + gap }; return d }
            for k in (i + 1)..<ref { d += h(k) + gap }
            return -d
        }

        for (i, b) in built {
            if i < lo || i > top { b.container.isHidden = true; continue }
            b.container.isHidden = false
            let o0 = off(i, from: f0), o1 = off(i, from: f1)
            let o = o0 + (o1 - o0) * frac
            let y = lens * tanh(o / lens)
            let d = abs(Double(i) - pos)
            let sc = CGFloat(max(0.45, 1 - 0.16 * d))
            b.container.position = CGPoint(x: bounds.midX, y: bounds.midY - y)
            b.container.transform = CATransform3DMakeScale(sc, sc, 1)
            b.container.opacity = Float(max(0, 1 - 0.3 * max(0, d - 0.15)))

            // the whole line lights up when its timestamp arrives: no guessing about individual words
            let target: CGFloat = i == cur ? 1 : 0
            b.lit += (target - b.lit) * (target > b.lit ? 0.22 : 0.10)
            let base: CGFloat = i < cur ? 0.38 : 0.45
            let a = base + (1 - base) * b.lit
            let col = mix((1, 1, 1), mix(hi, (1, 1, 1), 0.7), b.lit)
            let pop = 1 + 0.025 * b.lit * CGFloat(0.5 + 0.5 * pulse)
            b.container.transform = CATransform3DMakeScale(sc * pop, sc * pop, 1)
            for tl in b.words {
                tl.foregroundColor = CGColor(red: col.r, green: col.g, blue: col.b, alpha: a)
                tl.shadowColor = CGColor(red: hi.r, green: hi.g, blue: hi.b, alpha: 1)
                tl.shadowOpacity = Float(b.lit) * Float(0.5 + 0.4 * pulse)
            }
            b.cap?.foregroundColor = CGColor(gray: 1, alpha: 0.35 + 0.5 * b.lit)
        }
        if built.count > 60 {
            for i in Array(built.keys) where abs(i - f0) > 10 { built[i]?.container.removeFromSuperlayer(); built[i] = nil }
        }
    }
}

final class FSWindow: NSWindow {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onEscape?() } else { super.keyDown(with: e) } }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { onEscape?() } }
}

// MARK: - App

final class KeySlider: NSSlider { var key = "" }
final class Toggle: NSObject {
    let key: String, def: Double
    init(_ k: String, _ d: Double) { key = k; def = d }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    var item: NSStatusItem!
    var paletteItems: [NSMenuItem] = []
    var lastTrack = ""
    var fsWindow: FSWindow?
    var fsItem: NSMenuItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "light.max", accessibilityDescription: "Halo")
        buildMenu()
        rebuildWindows()
        Engine.shared.onVisible = { [weak self] v in self?.setVisible(v) }
        NowPlaying.shared.onTrack = { Engine.shared.decideAuto() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in self.rebuildWindows() }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(musicNote(_:)), name: NSNotification.Name("com.apple.Music.playerInfo"), object: nil)
        dnc.addObserver(self, selector: #selector(spotifyNote(_:)), name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil)
        if !S.d.bool(forKey: "setupDone") {                     // first run: start automatically at login
            S.d.set(true, forKey: "setupDone")
            try? SMAppService.mainApp.register()
        }
        Engine.shared.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        item.button?.performClick(nil)       // opening Halo from Launchpad again pops its menu
        return false
    }

    // MARK: windows

    func rebuildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = []; Engine.shared.views = []
        guard S.enabled else { return }
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.backgroundColor = .clear; w.isOpaque = false; w.hasShadow = false
            w.ignoresMouseEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            let v = GlowView(frame: NSRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor, screenFrame: screen.frame)
            w.contentView = v
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            windows.append(w); Engine.shared.views.append(v)
        }
        LockSpace.add(windows)
        if !Engine.shared.shown { windows.forEach { $0.orderOut(nil) } }
    }

    func setVisible(_ v: Bool) {
        if v { windows.forEach { $0.orderFrontRegardless() }; LockSpace.add(windows) }
        else { windows.forEach { $0.orderOut(nil) } }
    }

    // MARK: album art

    @objc func musicNote(_ n: Notification) { trackNote(n, app: "Music", bundle: "com.apple.Music") }
    @objc func spotifyNote(_ n: Notification) { trackNote(n, app: "Spotify", bundle: "com.spotify.client") }

    func trackNote(_ n: Notification, app: String, bundle: String) {
        if S.fullscreen { NowPlaying.shared.poll() }       // react to play/pause/skip right away
        guard let info = n.userInfo, (info["Player State"] as? String) == "Playing" else { return }
        let key = "\(app)|\(info["Name"] ?? "")|\(info["Artist"] ?? "")|\(info["Album"] ?? "")"
        guard key != lastTrack else { return }
        lastTrack = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.fetchArt(app: app, bundle: bundle) }
    }

    func fetchArt(app: String, bundle: String) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return }
        var err: NSDictionary?
        if app == "Music" {
            let src = "tell application \"Music\" to return data of artwork 1 of current track"
            guard let desc = NSAppleScript(source: src)?.executeAndReturnError(&err), err == nil,
                  let img = NSImage(data: desc.data) else { NSLog("Halo: no Music artwork \(String(describing: err))"); return }
            useArt(img)
        } else {
            let src = "tell application \"Spotify\" to return artwork url of current track"
            guard let desc = NSAppleScript(source: src)?.executeAndReturnError(&err), err == nil,
                  let s = desc.stringValue, let url = URL(string: s) else { NSLog("Halo: no Spotify artwork \(String(describing: err))"); return }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                if let data = data, let img = NSImage(data: data) { DispatchQueue.main.async { self.useArt(img) } }
            }.resume()
        }
    }

    func useArt(_ img: NSImage) {
        DispatchQueue.global(qos: .utility).async {
            let cols = extractColors(img)
            DispatchQueue.main.async { if cols.count == 5 { Engine.shared.albumTarget = cols } }
        }
    }

    // MARK: menu

    func buildMenu() {
        let m = NSMenu()
        let st = NSMenuItem(title: "Audio: starting\u{2026}", action: #selector(openPrivacy), keyEquivalent: "")
        Engine.shared.statusItem = st; m.addItem(st)
        m.addItem(.separator())
        m.addItem(toggle("Enabled", "enabled", 1))
        let fsi = NSMenuItem(title: "Full Screen Lyrics Mode (Esc to exit)", action: #selector(toggleFullscreen(_:)), keyEquivalent: "")
        fsItem = fsi; m.addItem(fsi)

        let colors = NSMenuItem(title: "Colors", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (i, p) in palettes.enumerated() {
            let it = NSMenuItem(title: p.name, action: #selector(pickPalette(_:)), keyEquivalent: "")
            it.tag = i; it.state = i == S.palette ? .on : .off
            paletteItems.append(it); sub.addItem(it)
            if i == 2 { sub.addItem(.separator()) }
        }
        colors.submenu = sub; m.addItem(colors)

        m.addItem(.separator())
        m.addItem(sliderItem("Thickness", "thickness", 1, 20, Double(S.thickness)))
        m.addItem(sliderItem("Glow", "glow", 0, 2.5, Double(S.glow)))
        m.addItem(sliderItem("Sensitivity", "sensitivity", 0.3, 3, S.sensitivity))
        m.addItem(sliderItem("Wave (0 = even, 1 = per-frequency)", "wave", 0, 1, S.wave))
        m.addItem(.separator())

        let opts = NSMenuItem(title: "Options", action: nil, keyEquivalent: "")
        let o = NSMenu()
        o.addItem(toggle("Music Sync (off = steady glow)", "music", 1))
        o.addItem(toggle("Auto Show/Hide With Music", "auto", 1))
        o.addItem(toggle("Show on Lock Screen & Screen Saver", "lock", 1))
        o.addItem(toggle("Hide Edge When Cursor Is Near", "hover", 1))
        o.addItem(toggle("Smart Settings in Full Screen", "smart", 1))
        o.addItem(toggle("Pronunciation for Foreign Lyrics", "pron", 1))
        o.addItem(toggle("Flip Wave Direction", "flip", 0))
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        o.addItem(login)
        opts.submenu = o; m.addItem(opts)

        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = m
    }

    func toggle(_ title: String, _ key: String, _ def: Double) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(flip(_:)), keyEquivalent: "")
        it.representedObject = Toggle(key, def)
        it.state = S.num(key, def) > 0 ? .on : .off
        return it
    }

    @objc func flip(_ i: NSMenuItem) {
        guard let t = i.representedObject as? Toggle else { return }
        let on = S.num(t.key, t.def) > 0
        S.d.set(on ? 0 : 1, forKey: t.key)
        i.state = on ? .off : .on
        if t.key == "enabled" || t.key == "lock" { rebuildWindows() }
    }

    @objc func toggleLogin(_ i: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("Halo login item error: \(error)") }
        i.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    func sliderItem(_ title: String, _ key: String, _ lo: Double, _ hi: Double, _ val: Double) -> NSMenuItem {
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 40))
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11); label.frame = NSRect(x: 14, y: 22, width: 225, height: 14)
        let s = KeySlider(value: val, minValue: lo, maxValue: hi, target: self, action: #selector(slid(_:)))
        s.key = key; s.frame = NSRect(x: 12, y: 3, width: 226, height: 18)
        box.addSubview(label); box.addSubview(s)
        let it = NSMenuItem(); it.view = box; return it
    }

    @objc func slid(_ s: KeySlider) { S.d.set(s.doubleValue, forKey: s.key) }
    @objc func toggleFullscreen(_ i: NSMenuItem) { S.fullscreen ? exitFullscreen() : enterFullscreen() }

    func enterFullscreen() {
        guard let screen = NSScreen.screens.first else { return }
        let w = FSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver
        w.backgroundColor = .black; w.isOpaque = true; w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let v = FullscreenView(frame: NSRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor)
        w.contentView = v
        w.setFrame(screen.frame, display: true)
        w.onEscape = { [weak self] in self?.exitFullscreen() }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        fsWindow = w
        Engine.shared.fsView = v
        S.fullscreen = true
        fsItem?.state = .on
        NowPlaying.shared.start()
        Engine.shared.decideAuto()
    }

    func exitFullscreen() {
        S.fullscreen = false
        NSApp.presentationOptions = []
        fsWindow?.orderOut(nil); fsWindow = nil
        Engine.shared.fsView = nil
        NowPlaying.shared.stop()
        fsItem?.state = .off
    }

    @objc func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    @objc func pickPalette(_ i: NSMenuItem) {
        S.d.set(i.tag, forKey: "palette")
        paletteItems.forEach { $0.state = $0.tag == i.tag ? .on : .off }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
