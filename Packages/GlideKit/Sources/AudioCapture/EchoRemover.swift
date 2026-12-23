import Accelerate

/// Takes the call out of the microphone's track, which hears it when it plays from the Mac's speakers. Both tracks are 16 kHz.
///
/// Every two seconds it finds how much later the microphone hears the call, then fits, for each pitch, the mix of the call's last
/// tenth of a second that best explains the microphone's sound: that's the room. The fit is subtracted, and what's left of the
/// echo turned down. The user's voice doesn't follow the call, so it stays. With headphones nothing ever matches, and the track comes back as it was.
public struct EchoRemover: Sendable {
    private static let size = 512, hop = 256, bins = 256
    /// In frames of 16 ms: the length of the room's echo, and how much of the past it's worked out from.
    private static let taps = 8, memory = 375
    /// How far the microphone's track can be ahead of the call's, as they line up to a tenth of a second, and behind it.
    private static let early = 8, late = 62
    /// How far ahead it's looked for. Someone else's speakers send the user's own voice back in the call a moment after they said it,
    /// so a match past `early` is the user, and stays.
    private static let ahead = 62
    /// How alike the two have to sound before anything is removed. Echo is above 0.4 within a few seconds; unrelated speech reaches 0.3.
    private static let match: Float = 0.4

    private nonisolated(unsafe) static let fft = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))!
    private static let window = (0..<size).map { sin(.pi * (Float($0) + 0.5) / Float(size)) }

    /// A track as frames, one list per pitch, and the sound that doesn't fill a frame yet.
    private struct Spectrum: Sendable {
        var real: [[Float]], imaginary: [[Float]]
        var rest: [Float] = []
        /// The first frame still here, and one past the last.
        var start: Int
        var end: Int { start + real[0].count }

        /// Starts with frames of `silence` from before the recording.
        init(silence: Int = 0) {
            start = -silence
            real = [[Float]](repeating: [Float](repeating: 0, count: silence), count: bins)
            imaginary = real
        }

        mutating func add(_ samples: [Float]) {
            rest += samples
            var from = 0, re = [Float](repeating: 0, count: bins), im = re, frame = [Float](repeating: 0, count: size)
            while rest.count - from >= size {
                rest.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + from, 1, window, 1, &frame, 1, vDSP_Length(size)) }
                EchoRemover.transform(&frame, &re, &im)
                for k in 0..<bins { real[k].append(re[k]); imaginary[k].append(im[k]) }
                from += hop
            }
            rest.removeFirst(from)
        }

        mutating func forget(before frame: Int) {
            let count = max(0, frame - start)
            for k in 0..<bins { real[k].removeFirst(count); imaginary[k].removeFirst(count) }
            start += count
        }
    }

    private var mic = Spectrum(), call = Spectrum(silence: late + taps)
    private var heard = 0, played = 0, returned = 0
    /// Silence put in for a call that had sent nothing for a while, which its track fills in itself once it does.
    private var standIn = 0
    /// The next frame to clean, and the half of the last one that the next is added to.
    private var next = 0
    private var tail = [Float](repeating: 0, count: hop)
    /// How many frames later the microphone hears the call, once it has. Never forgotten: without echo the fit comes out near zero.
    private(set) var delay: Int?
    private var echoPower = [Float](repeating: 0, count: bins), restPower = [Float](repeating: 0, count: bins)
    /// How much of the microphone's sound was kept lately.
    private var kept: Float = 1

    /// With the `delay` an earlier listen found, echo goes from the first second.
    public init(delay: Int? = nil) { self.delay = delay }

    /// More of both tracks in, and the microphone's sound without the call's out. That runs about a fifth of a second behind, until the `last`.
    public mutating func clean(mic samples: [Float], call other: [Float], last: Bool = false) -> [Float] {
        mic.add(samples)
        heard += samples.count
        let filled = min(standIn, other.count)
        standIn -= filled
        call.add(Array(other[filled...]))
        played += other.count - filled
        if heard - played > 16_000 || last {
            let missing = max(0, heard - played)
            standIn += missing
            played += missing
            call.add([Float](repeating: 0, count: missing))
        }
        if last {
            mic.add([Float](repeating: 0, count: Self.size))
            call.add([Float](repeating: 0, count: (Self.early + 4) * Self.hop + Self.size))
        }
        var cleaned: [Float] = []
        let ready = min(mic.end, call.end - Self.early - 2)
        while next < ready {
            let end = min(ready, next + 125)
            cleaned += clean(next..<end)
            next = end
            mic.forget(before: next - Self.memory)
            call.forget(before: next - Self.memory - Self.late - Self.taps)
        }
        if last { cleaned.removeLast(max(0, returned + cleaned.count - heard)) }
        returned += cleaned.count
        return cleaned
    }

    private mutating func clean(_ frames: Range<Int>) -> [Float] {
        let known = max(mic.start, frames.upperBound - Self.memory)..<frames.upperBound
        findDelay(known.lowerBound..<max(known.lowerBound, min(known.upperBound, call.end - Self.ahead)))
        // The lowest and highest pitch share the first place. No voice has either, so they're left alone.
        let echo = delay.map { delay in (1..<Self.bins).map { echoed($0, frames, from: known, delay: delay) } }
        var out: [Float] = []
        var re = [Float](repeating: 0, count: Self.bins), im = re, frame = [Float](repeating: 0, count: Self.size)
        for (i, t) in frames.enumerated() {
            var before: Float = 0, after: Float = 0
            for k in 0..<Self.bins {
                (re[k], im[k]) = (mic.real[k][t - mic.start], mic.imaginary[k][t - mic.start])
                guard let echo, k > 0 else { continue }
                let whole = re[k] * re[k] + im[k] * im[k]
                before += whole
                let (er, ei) = (echo[k - 1].re[i], echo[k - 1].im[i])
                re[k] -= er
                im[k] -= ei
                let rest = re[k] * re[k] + im[k] * im[k]
                echoPower[k] = 0.5 * echoPower[k] + 0.5 * (er * er + ei * ei)
                restPower[k] = 0.5 * restPower[k] + 0.5 * rest
                // Never louder than it was: a fit that's off must not put the call into a quiet microphone.
                let gain = max(0.03, 1 - 0.2 * echoPower[k] / max(restPower[k], 1e-12)) * min(1, (whole / max(rest, 1e-12)).squareRoot())
                re[k] *= gain
                im[k] *= gain
                after += re[k] * re[k] + im[k] * im[k]
            }
            if echo != nil {
                kept = 0.6 * kept + 0.4 * (before > 0 ? after / before : 1)
                // Nearly all of it was echo, and the trace that's left can still be read as words.
                if kept < 0.05 { (re, im) = ([Float](repeating: 0, count: Self.bins), [Float](repeating: 0, count: Self.bins)) }
            }
            Self.restore(&re, &im, &frame)
            for n in 0..<Self.hop { out.append(tail[n] + frame[n] * Self.window[n]) }
            for n in 0..<Self.hop { tail[n] = frame[n + Self.hop] * Self.window[n + Self.hop] }
        }
        return out
    }

    /// Looks for the delay at which the two tracks get louder and quieter together, in bands of 250 Hz up to 4 kHz.
    private mutating func findDelay(_ known: Range<Int>) {
        let bands = 16, wide = 8, count = known.count
        guard count > 60 else { return }
        func loudness(_ track: Spectrum, _ range: Range<Int>) -> [[Float]] {
            (0..<bands).map { band in
                var sum = [Float](repeating: 0, count: range.count)
                for k in (band * wide + 1)...(band * wide + wide) {
                    for (i, t) in range.enumerated() {
                        let re = track.real[k][t - track.start], im = track.imaginary[k][t - track.start]
                        sum[i] += re * re + im * im
                    }
                }
                return sum.map { ($0 + 1e-9).squareRoot().squareRoot() }
            }
        }
        let heard = loudness(mic, known), played = loudness(call, (known.lowerBound - Self.late)..<(known.upperBound + Self.ahead))
        let n = vDSP_Length(count)
        /// The average correlation over the bands.
        func alike(_ delay: Int) -> Float {
            var total: Float = 0
            for (a, b) in zip(heard, played) {
                var sa: Float = 0, sb: Float = 0, aa: Float = 0, bb: Float = 0, ab: Float = 0
                b.withUnsafeBufferPointer { b in
                    let b = b.baseAddress! + Self.late - delay
                    vDSP_sve(a, 1, &sa, n)
                    vDSP_sve(b, 1, &sb, n)
                    vDSP_svesq(a, 1, &aa, n)
                    vDSP_svesq(b, 1, &bb, n)
                    vDSP_dotpr(a, 1, b, 1, &ab, n)
                }
                let va = aa - sa * sa / Float(count), vb = bb - sb * sb / Float(count)
                if va > 1e-9, vb > 1e-9 { total += (ab - sa * sb / Float(count)) / (va * vb).squareRoot() }
            }
            return total / Float(bands)
        }
        let best = (-Self.ahead...Self.late).map { (delay: $0, alike: alike($0)) }.max { $0.alike < $1.alike }!
        if best.delay >= -Self.early, best.alike > Self.match, best.alike > (delay.map(alike) ?? 0) + 0.05 { delay = best.delay }
    }

    /// The call's part of pitch `k` over `frames`: the mix of the call's frames that comes closest to the microphone's over `known`.
    private func echoed(_ k: Int, _ frames: Range<Int>, from known: Range<Int>, delay: Int) -> (re: [Float], im: [Float]) {
        let taps = Self.taps, count = vDSP_Length(known.count)
        // The delay found is where the echo is loudest, which can be just after it starts.
        let first = delay - 2
        var a = [SIMD2<Double>](repeating: .zero, count: taps * taps), b = [SIMD2<Double>](repeating: .zero, count: taps)
        call.real[k].withUnsafeBufferPointer { xr in call.imaginary[k].withUnsafeBufferPointer { xi in
            mic.real[k].withUnsafeBufferPointer { yr in mic.imaginary[k].withUnsafeBufferPointer { yi in
                typealias Frames = (re: UnsafePointer<Float>, im: UnsafePointer<Float>)
                func x(_ tap: Int) -> Frames {
                    let at = known.lowerBound - first - tap - call.start
                    return (xr.baseAddress! + at, xi.baseAddress! + at)
                }
                /// The sum of conj(p)·q.
                func dot(_ p: Frames, _ q: Frames) -> SIMD2<Double> {
                    var rr: Float = 0, ii: Float = 0, ri: Float = 0, ir: Float = 0
                    vDSP_dotpr(p.re, 1, q.re, 1, &rr, count)
                    vDSP_dotpr(p.im, 1, q.im, 1, &ii, count)
                    vDSP_dotpr(p.re, 1, q.im, 1, &ri, count)
                    vDSP_dotpr(p.im, 1, q.re, 1, &ir, count)
                    return SIMD2(Double(rr + ii), Double(ri - ir))
                }
                let y = (re: yr.baseAddress! + known.lowerBound - mic.start, im: yi.baseAddress! + known.lowerBound - mic.start)
                for l in 0..<taps {
                    for m in l..<taps {
                        let v = dot(x(l), x(m))
                        a[l * taps + m] = v
                        a[m * taps + l] = SIMD2(v.x, -v.y)
                    }
                    b[l] = dot(x(l), y)
                }
            } }
        } }
        let power = (0..<taps).reduce(0) { $0 + a[$1 * taps + $1].x } / Double(taps)
        for l in 0..<taps { a[l * taps + l].x += power * 0.001 + 1e-9 }
        let mix = Self.solve(a, b)
        var re = [Float](repeating: 0, count: frames.count), im = re
        for l in 0..<taps {
            let wr = Float(mix[l].x), wi = Float(mix[l].y), at = frames.lowerBound - first - l - call.start
            for i in 0..<frames.count {
                let xr = call.real[k][at + i], xi = call.imaginary[k][at + i]
                re[i] += wr * xr - wi * xi
                im[i] += wr * xi + wi * xr
            }
        }
        return (re, im)
    }

    /// Solves `a` w = `b` for complex numbers. `a` is positive definite, so no row needs swapping.
    private static func solve(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> [SIMD2<Double>] {
        func times(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x * q.x - p.y * q.y, p.x * q.y + p.y * q.x) }
        func over(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> SIMD2<Double> { times(p, SIMD2(q.x, -q.y)) / (q.x * q.x + q.y * q.y) }
        let n = b.count
        var a = a, w = b
        for i in 0..<n {
            for row in i + 1..<n {
                let factor = over(a[row * n + i], a[i * n + i])
                for column in i..<n { a[row * n + column] -= times(factor, a[i * n + column]) }
                w[row] -= times(factor, w[i])
            }
        }
        for i in (0..<n).reversed() {
            for column in i + 1..<n { w[i] -= times(a[i * n + column], w[column]) }
            w[i] = over(w[i], a[i * n + i])
        }
        return w
    }

    private static func transform(_ frame: inout [Float], _ re: inout [Float], _ im: inout [Float]) {
        re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
            var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
            frame.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(bins)) }
            vDSP_fft_zrip(fft, &split, 1, 9, FFTDirection(FFT_FORWARD))
        } }
    }

    private static func restore(_ re: inout [Float], _ im: inout [Float], _ frame: inout [Float]) {
        re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
            var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
            vDSP_fft_zrip(fft, &split, 1, 9, FFTDirection(FFT_INVERSE))
            frame.withUnsafeMutableBytes { vDSP_ztoc(&split, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(bins)) }
        } }
        vDSP.multiply(1 / Float(2 * size), frame, result: &frame)
    }
}
