// basstap.swift
//
// Feel the bass of whatever your Mac is playing, through the trackpad's haptic motor.
//
//   system audio ──▶ low-pass ──▶ level + pitch + kicks ──▶ haptic motor ──▶ your fingers
//   (Core Audio tap)  (<150 Hz)    (per audio buffer)       (sine tones)
//
// Build (needs Xcode or the Command Line Tools, macOS 14.2 or later): run `make`, which does
//
//   swiftc -O -swift-version 5 basstap.swift -o basstap -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
//   codesign -f -s - --identifier io.github.w0rse.basstap basstap
//
// The Info.plist built into the binary and the signature give basstap its own name in macOS's privacy
// settings, so the audio permission is asked for "basstap" and not for whichever app launched it.
// Rebuilding changes the signature, and macOS asks again.
//
// Run:
//
//   ./basstap sweep            feel a tone glide 30 → 300 Hz; note where the trackpad is strongest
//   ./basstap tone 120         a steady tone at 120 Hz
//   ./basstap rattle 50        a steady 50 Hz bass note the way `follow` plays it (compare: tone 50)
//   ./basstap kick             thumps at 87 bpm (half-time dnb), no audio needed
//   ./basstap                  follow system audio: rest your fingers on the trackpad and play music
//
// Options for following audio (--floor, --sub and --rattle also shape `rattle`):
//
//   --floor 75      half the frequency where the motor hits hardest (on a MacBook Pro the sweep peaks
//                   around 150 Hz). A bass note is played through its harmonics around 2×floor.
//   --rattle 1.0    how deeply the tone pulses at the bass note's own rate (0…1). 1 is a full rattle,
//                   0 a smooth buzz at the one harmonic nearest 2×floor.
//   --sub 0.3       share of the strength given to the bass note at its real pitch, played underneath
//                   (weaker under the fingers, but it's the actual note). 0 turns it off.
//   --kick-level 1.0  strength of the thump on kicks (0…2), next to a bassline at up to 1
//   --duck 1.0      how far the bass steps back around a kick so the thump is felt (0…1). At 1 the
//                   thump plays alone and the bass swells back over 100 ms; at 0 they play together.
//   --pitch 150     don't follow the bass note; always vibrate at this one frequency
//   --gain 1.0      overall strength multiplier (the motor is never driven past its normal maximum)
//   --delay <ms>    hold the haptics back by this many ms. Without it, basstap uses the delay your
//                   output device reports (Bluetooth headphones: 150–250 ms), so that the thump lands
//                   with the sound. Give a number if it still feels early (raise it) or late (lower it).
//   --cutoff 150    low-pass frequency: what counts as bass
//   --kick-sens 1.5 how far the bass must jump over its recent average to count as a kick (lower = more)
//   --no-kick       no extra thump on kicks
//   --external      use an external Magic Trackpad instead of the built-in one
//
// The motor calls are from MultitouchSupport, a private macOS framework, so a macOS update can break
// this. Audio comes from a Core Audio process tap, which needs the "System Audio Recording" permission
// for basstap.
//
// The code that opens the trackpad motor and plays tones on it is taken from NO SPEAKER
// (github.com/os6/nospeaker, Copyright (c) 2026 Cody Collier, MIT License). The audio tap follows
// the approach of AudioTee (github.com/makeusabrew/audiotee). See LICENSE.

import AVFoundation
import AudioToolbox
import CoreAudio
import Darwin
import Foundation

// MARK: - Clock, exit

var stopRequested = false
var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let ticksPerSecond = 1e9 * Double(timebase.denom) / Double(timebase.numer)
let t0 = mach_absolute_time()
func now() -> Double { Double(mach_absolute_time() - t0) / ticksPerSecond }
func ticks(_ seconds: Double) -> UInt64 { UInt64(max(0, seconds) * ticksPerSecond) }

/// Waits for a moment on the clock: sleeps, and spins only for the last ~1.5 ms.
func waitUntil(_ t: UInt64) {
    let margin = ticks(0.0015)
    while !stopRequested {
        let n = mach_absolute_time()
        if n >= t { return }
        if t - n > margin { usleep(useconds_t(Double(t - n - margin) / ticksPerSecond * 1e6)) }
    }
}

func die(_ message: String) -> Never {
    fputs("\nbasstap: \(message)\n\n", stderr)
    exit(1)
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func option(_ name: String) -> Double? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count, let v = Double(args[i + 1]) else { die("\(name) needs a number after it.") }
    args.removeSubrange(i...(i + 1))
    return v
}

let usage = """
basstap: feel the bass of what your Mac is playing, through the trackpad.

  basstap                 follow system audio (rest your fingers on the trackpad)
  basstap sweep [from to] a tone gliding from 30 to 300 Hz, to find where your trackpad is strongest
  basstap tone <hz> [s]   a steady tone
  basstap rattle <hz> [s] a steady bass note the way it's played when following audio
  basstap kick [bpm]      thumps on a beat, no audio needed

  --floor 75  --rattle 1.0  --sub 0.3  --kick-level 1.0  --duck 1.0  --no-kick  --kick-sens 1.5
  --pitch <hz>  --gain 1.0  --delay <ms>  --cutoff 150  --external
"""

if flag("--help") || flag("-h") { print(usage); exit(0) }
let useExternal = flag("--external")
let noKick = flag("--no-kick")
let kickLevelOption = option("--kick-level") ?? 1
let duck = option("--duck") ?? 1
if duck < 0 || duck > 1 { die("--duck should be between 0 and 1.") }
let kickLevel = noKick ? 0 : kickLevelOption
let floorHz = option("--floor") ?? 75
let subShare = option("--sub") ?? 0.3
let rattle = option("--rattle") ?? 1
if subShare < 0 || subShare > 1 { die("--sub should be between 0 and 1.") }
if rattle < 0 || rattle > 1 { die("--rattle should be between 0 and 1.") }
if kickLevel < 0 || kickLevel > 2 { die("--kick-level should be between 0 and 2.") }
let fixedPitch = option("--pitch")
let gain = option("--gain") ?? 1
let delayOption = option("--delay")
let delayMs = delayOption ?? 0
let cutoffHz = option("--cutoff") ?? 150
let kickSens = option("--kick-sens") ?? 1.5
if floorHz < 15 || floorHz > 1000 { die("--floor should be between 15 and 1000 Hz.") }
if delayMs < 0 || delayMs > 2000 { die("--delay should be between 0 and 2000 ms.") }
if cutoffHz < 40 || cutoffHz > 500 { die("--cutoff should be between 40 and 500 Hz.") }
if let unknown = args.first(where: { $0.hasPrefix("--") }) { die("unknown option \(unknown). See basstap --help.") }

// MARK: - The audio permission

/// macOS files the System Audio Recording permission under the app "responsible" for a process: for a
/// command-line tool, the terminal that launched it. A terminal that never asks for that permission
/// gets silence and no prompt. So basstap starts itself again as its own responsible process (same
/// pid, same terminal), and macOS asks about "basstap" by name.
func relaunchAsOwnApp() {
    guard getenv("BASSTAP_OWN") == nil else { return }
    typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return }
    var attr: posix_spawnattr_t?
    guard posix_spawnattr_init(&attr) == 0 else { return }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETEXEC))
    guard unsafeBitCast(p, to: Disclaim.self)(&attr, 1) == 0 else { return }
    var size = UInt32(0)
    _NSGetExecutablePath(nil, &size)
    var path = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&path, &size) == 0 else { return }
    setenv("BASSTAP_OWN", "1", 1)
    let argv = CommandLine.arguments.map { strdup($0) } + [nil]
    let env = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [strdup("BASSTAP_OWN=1"), nil]
    posix_spawn(nil, path, nil, &attr, argv, env)   // returns only if it failed
}

/// Asks macOS for the permission before any audio is set up, so a "no" is reported as a "no"
/// and not as silence. (TCC is a private framework; if these calls are gone, carry on without them.)
func requestAudioPermission() {
    typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW),
          let pre = dlsym(tcc, "TCCAccessPreflight"), let req = dlsym(tcc, "TCCAccessRequest") else { return }
    let service = "kTCCServiceAudioCapture" as CFString
    if unsafeBitCast(pre, to: Preflight.self)(service, nil) == 0 { return }   // already allowed
    fputs("  macOS is asking whether basstap may record system audio. Choose Allow.\n", stderr)
    let answered = DispatchSemaphore(value: 0)
    var granted = false
    unsafeBitCast(req, to: Request.self)(service, nil) { granted = $0; answered.signal() }
    while answered.wait(timeout: .now() + 0.2) == .timedOut { if stopRequested { exit(0) } }
    if !granted {
        die("""
        macOS didn't allow basstap to hear system audio.
          Open System Settings > Privacy & Security > Screen & System Audio Recording and, under
          "System Audio Recording Only", switch on basstap (or add it with +). Then run it again.
        """)
    }
}

if (args.first ?? "follow") == "follow" { relaunchAsOwnApp() }

// MARK: - The haptic motor (MultitouchSupport, resolved at run time)

let mt = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
func sym<T>(_ name: String, _: T.Type) -> T? {
    guard let mt, let p = dlsym(mt, name) else { return nil }
    return unsafeBitCast(p, to: T.self)
}

typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
typealias GetID = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
typealias IsBuiltIn = @convention(c) (UnsafeMutableRawPointer) -> Bool
typealias ActuatorCreate = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
typealias ActuatorOpen = @convention(c) (CFTypeRef) -> Int32
typealias ActuatorClose = @convention(c) (CFTypeRef) -> Int32
typealias ActuationCreate = @convention(c) (CFDictionary, Int32) -> UnsafeMutableRawPointer?
typealias ActuationPlay = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32, Float, Float) -> Int32

let createList = sym("MTDeviceCreateList", CreateList.self)
let getID = sym("MTDeviceGetDeviceID", GetID.self)
let isBuiltIn = sym("MTDeviceIsBuiltIn", IsBuiltIn.self)
let actuatorCreate = sym("MTActuatorCreateFromDeviceID", ActuatorCreate.self)
let actuatorOpen = sym("MTActuatorOpen", ActuatorOpen.self)
let actuatorClose = sym("MTActuatorClose", ActuatorClose.self)
let actuationCreate = sym("MTActuationCreateFromDictionary", ActuationCreate.self)
let actuationPlay = sym("MTActuationActuate", ActuationPlay.self)

/// Kept alive for as long as the program runs: the device pointers belong to this list.
var deviceList: CFArray?

func openMotor(external: Bool) -> CFTypeRef {
    guard let createList, let getID, let actuatorCreate, let actuatorOpen, actuationCreate != nil, actuationPlay != nil else {
        die("this version of macOS doesn't have the trackpad functions this needs (MultitouchSupport changed).")
    }
    guard let list = createList()?.takeRetainedValue(), CFArrayGetCount(list) > 0 else {
        die("no trackpad found.")
    }
    deviceList = list
    var ids: [(id: UInt64, builtIn: Bool)] = []
    for i in 0..<CFArrayGetCount(list) {
        guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
        let dev = UnsafeMutableRawPointer(mutating: raw)
        var id: UInt64 = 0
        if getID(dev, &id) == 0 { ids.append((id, isBuiltIn?(dev) ?? false)) }
    }
    let candidates = external ? ids.filter { !$0.builtIn } : ids.sorted { $0.builtIn && !$1.builtIn }
    for d in candidates {
        if let ref = actuatorCreate(d.id)?.takeRetainedValue(), actuatorOpen(ref) == 0 { return ref }
    }
    die(external
        ? "--external was given, but no external Force Touch trackpad was found."
        : "found a trackpad, but couldn't open its haptic motor. It needs a Force Touch trackpad (MacBooks from 2015, Magic Trackpad 2 or newer).")
}

var motor: CFTypeRef?
var motorPointer: UnsafeMutableRawPointer?

/// Plays sine tones (Hz, relative strength) together for `ms` at overall `level` (0…1).
/// Strengths are scaled to add up to 1, and level is capped at 1: the motor's normal maximum.
///
/// The motor refuses a segment, and plays nothing for it, when strong segments come too fast. Measured
/// on a MacBook Pro at full strength: a third of 8–16 ms segments are refused, about one in eight at
/// 20–35 ms, none at 50 ms. So segments are about 50 ms long (see `segment`). As a safety net, the
/// drive is also held under a ceiling (as RMS; a full-strength sine is 0.71) that backs off on each
/// refusal and comes back while there are none: a slightly lower strength feels better than gaps.
func play(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Double) {
    guard let motorPointer, !tones.isEmpty else { return }
    let sum = max(tones.reduce(0) { $0 + $1.amp }, 0.0001)
    let rmsAtFull = sqrt(tones.reduce(0) { $0 + ($1.amp / sum) * ($1.amp / sum) } / 2)
    var level = min(1, max(0, level))
    let held = level * rmsAtFull > ceiling
    if held { level = ceiling / rmsAtFull }
    let shape: [String: Any] = [
        "BaseWaveform": ["Type": "Gaussian", "Amplitude": 0.0, "DurationMS": ms],
        "Tones": tones.map { ["Type": "Sine", "Amplitude": $0.amp / sum, "DurationMS": ms, "DelayMS": 0.0, "FrequencykHz": $0.hz / 1000] },
    ]
    guard let act = actuationCreate!(shape as CFDictionary, 0) else { return }
    if actuationPlay!(act, motorPointer, 0, Float(level), 0) != 0 {
        refusals += 1
        ceiling = max(0.35, ceiling * 0.93)
    } else if held {
        ceiling = min(0.71, ceiling * 1.01)
    }
    Unmanaged<AnyObject>.fromOpaque(act).release()
}
var ceiling = 0.71
var refusals = 0        // segments the motor refused; reported on exit

/// The tones that make one bass note felt. The note's harmonic nearest the motor's strongest
/// frequency (2×floor) is the main one, with the harmonics either side of it at half strength.
/// Three neighbouring harmonics add up to a tone that swells and dies once per period of the note:
/// a rattle at the bass note's own rate, carried by frequencies the motor is strong at.
/// The note at its real pitch goes underneath (--sub). Strengths add up to 1.
func voice(_ f: Double) -> [(hz: Double, amp: Double)] {
    let k = max(1, Int((2 * floorHz / f).rounded()))
    var amps: [Int: Double] = [k: 1, k + 1: 0.5 * rattle]
    if k > 1 { amps[k - 1] = 0.5 * rattle }
    let scale = (k > 1 ? 1 - subShare : 1) / amps.values.reduce(0, +)
    for h in amps.keys { amps[h]! *= scale }
    if k > 1 { amps[1, default: 0] += subShare }
    return amps.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { (Double($0.key) * f, $0.value) }
}

/// A segment length close to 50 ms that holds a whole number of periods of `hz`, so back-to-back
/// segments join without a click. (Shorter segments get refused by the motor: see `play`.)
func segment(_ hz: Double) -> Double { max(1, (0.05 * hz).rounded()) / hz }

/// A kick, as one segment: two tones 8 Hz apart around the motor's strongest frequency. They start
/// in step and drift apart until they cancel out 62.5 ms later, so the thump lands at full strength
/// and fades by itself.
func kickTones() -> [(hz: Double, amp: Double)] { [(2 * floorHz - 4, 0.5), (2 * floorHz + 4, 0.5)] }
let kickLength = 0.0625

// MARK: - Test modes (no audio)

/// Holds a steady sound: the plain tone at `hz`, or (voiced) the same tones `follow` plays for that bass note.
func tone(_ hz: Double, seconds: Double, voiced: Bool = false) {
    let tones = voiced ? voice(hz) : [(hz: hz, amp: 1.0)]
    let start = mach_absolute_time()
    var t = 0.0
    while t < seconds && !stopRequested {
        let seg = segment(hz)
        play(tones, ms: seg * 1000, level: gain)
        t += seg
        waitUntil(start + ticks(t))
    }
}

func sweep(from: Double, to: Double, seconds: Double) {
    let start = mach_absolute_time()
    var t = 0.0, lastPrint = -1.0
    while t < seconds && !stopRequested {
        let f = from * pow(to / from, t / seconds)
        let seg = segment(f)
        play([(f, 1)], ms: seg * 1000, level: gain)
        if t - lastPrint > 0.1 { fputs(String(format: "\r  %4.0f Hz ", f), stderr); lastPrint = t }
        t += seg
        waitUntil(start + ticks(t))
    }
    fputs("\n", stderr)
}

func kicks(bpm: Double) {
    let beat = 60 / bpm
    let start = mach_absolute_time()
    var n = 0
    while !stopRequested {
        play(kickTones(), ms: kickLength * 1000, level: gain)
        n += 1
        waitUntil(start + ticks(Double(n) * beat))
    }
}

/// A question for your fingers: what does the motor do with a segment that arrives while another is
/// still playing? A soft one-second tone starts, and 0.3 s in, a short strong one is sent.
func overlap() {
    fputs("""
      a soft 1 s tone, with a short strong one sent 0.3 s in. Which did you feel?
        a) the soft tone the whole second, with a bump on top early on   (segments mix)
        b) the soft tone, the bump, then nothing                         (a new segment replaces the old)
        c) the soft tone the whole second, then the bump at the end      (segments queue)

    """, stderr)
    let hz = 2 * floorHz
    let start = mach_absolute_time()
    play([(hz, 1)], ms: 1000, level: 0.25)
    waitUntil(start + ticks(0.3))
    play([(hz, 1)], ms: 80, level: 0.7)
    waitUntil(start + ticks(1.4))
}

// MARK: - Bass analysis (runs on the audio thread)

struct Biquad {
    var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0

    static func make(lowpass: Bool, _ fc: Double, _ fs: Double, q: Double) -> Biquad {
        let w = 2 * Double.pi * fc / fs, c = cos(w), alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha
        var f = Biquad()
        if lowpass {
            f.b0 = (1 - c) / 2 / a0; f.b1 = (1 - c) / a0; f.b2 = (1 - c) / 2 / a0
        } else {
            f.b0 = (1 + c) / 2 / a0; f.b1 = -(1 + c) / a0; f.b2 = (1 + c) / 2 / a0
        }
        f.a1 = -2 * c / a0
        f.a2 = (1 - alpha) / a0
        return f
    }

    mutating func run(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// What the audio thread tells the haptics thread.
struct Control {
    var level = 0.0     // sustained bass strength, 0…1, relative to its own recent maximum
    var hz = 0.0        // the bass note's frequency, or 0 when there's no clear note
    var kicks = 0       // counts up by one on every kick
    var inputPeak = 0.0 // loudest sample seen since the start (0 means no audio is arriving)
    var buffers = 0     // audio buffers received
}

final class Shared {
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private var value = Control()
    init() { lock.initialize(to: os_unfair_lock()) }
    func set(_ c: Control) { os_unfair_lock_lock(lock); value = c; os_unfair_lock_unlock(lock) }
    func get() -> Control { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return value }
}
let shared = Shared()

final class Analyzer {
    let fs: Double
    private var hp: Biquad, lp1: Biquad, lp2: Biquad
    private var line: [Float], linePos = 0          // delay line (--delay)
    private var n = 0                               // samples seen
    private var fast = 0.0, slow = 0.0, peak = 0.0  // bass envelopes (quick: for spotting kicks)
    private var body = 0.0, bodyPeak = 0.0          // the sustained bass, and its own recent maximum
    private var inputPeak = 0.0, buffers = 0
    private var last = 0.0, armed = false, lastCross = 0.0, lastNote = 0
    private var periods: [Double] = []
    private var hz = 0.0
    private var hot = false, lastKick = -1_000_000, kickCount = 0
    private let attack: Double, release: Double, slowK: Double, peakDecay: Double
    private let bodyAttack: Double, bodyRelease: Double
    private let kickRatio: Double

    init(fs: Double, cutoff: Double, delayMs: Double, kickRatio: Double) {
        self.fs = fs
        self.kickRatio = kickRatio
        hp = Biquad.make(lowpass: false, 25, fs, q: 0.7071)
        // Two stages make a 4th-order Butterworth low-pass.
        lp1 = Biquad.make(lowpass: true, cutoff, fs, q: 0.5412)
        lp2 = Biquad.make(lowpass: true, cutoff, fs, q: 1.3066)
        line = [Float](repeating: 0, count: Int(delayMs / 1000 * fs))
        periods.reserveCapacity(8)
        func k(_ seconds: Double) -> Double { 1 - exp(-1 / (seconds * fs)) }
        attack = k(0.002); release = k(0.060); slowK = k(0.250)
        bodyAttack = k(0.015); bodyRelease = k(0.080)   // quick enough to follow the bassline's own rhythm
        peakDecay = pow(0.5, 1 / (6 * fs))   // the "loudest recent bass" halves every 6 s
    }

    func feed(_ input: Double) {
        var x = input
        let ax = abs(x)
        if ax > inputPeak { inputPeak = ax }
        if !line.isEmpty {
            let delayed = Double(line[linePos])
            line[linePos] = Float(x)
            linePos += 1
            if linePos == line.count { linePos = 0 }
            x = delayed
        }
        let b = lp2.run(lp1.run(hp.run(x)))
        let a = abs(b)
        fast += (a - fast) * (a > fast ? attack : release)
        slow += (fast - slow) * slowK
        peak = max(fast, peak * peakDecay)
        body += (a - body) * (a > body ? bodyAttack : bodyRelease)
        bodyPeak = max(body, bodyPeak * peakDecay)
        n += 1

        // Kick: the bass jumps well over its recent average.
        if hot {
            if fast < 1.2 * slow { hot = false }
        } else if fast > kickRatio * slow, fast > 0.3 * max(peak, 0.02) {
            hot = true
            if n - lastKick > Int(0.09 * fs) { kickCount += 1; lastKick = n }
        }

        // Pitch: time between upward zero crossings of the low-passed signal (bass is close to a sine).
        if b < -0.2 * fast { armed = true }
        if armed, last <= 0, b > 0 {
            armed = false
            let cross = Double(n - 1) + (-last / (b - last))
            let period = cross - lastCross
            lastCross = cross
            let f = fs / period
            if f >= 28, f <= 220 {
                periods.append(period)
                if periods.count > 5 { periods.removeFirst() }
                hz = fs / periods.sorted()[periods.count / 2]
                lastNote = n
            }
        }
        if hz > 0, n - lastNote > Int(0.12 * fs) { hz = 0; periods.removeAll(keepingCapacity: true) }
        last = b
    }

    /// Call once per audio buffer.
    func publish() {
        buffers += 1
        // Strength follows the sustained bass measured against its own recent maximum (not against the
        // kicks, which are louder and would leave the bassline faint), then is lifted a little
        // (x^0.75): enough that quieter notes come through, not so much that every note feels the same.
        let level = pow(min(1, body / max(bodyPeak, 0.01)), 0.75)
        shared.set(Control(level: level, hz: hz, kicks: kickCount, inputPeak: inputPeak, buffers: buffers))
    }
}

// MARK: - System audio (a Core Audio process tap on everything that's playing)

func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

var tapID = AudioObjectID(kAudioObjectUnknown)
var aggregateID = AudioObjectID(kAudioObjectUnknown)
var ioProcID: AudioDeviceIOProcID?
var analyzer: Analyzer?

/// How long the default output device takes to turn samples into sound, as the device reports it:
/// a few tens of ms for built-in speakers, 150–250 ms for Bluetooth headphones. The tap hears the
/// audio before that delay, so the haptics are held back by the same amount.
func outputDelay() -> (ms: Double, name: String) {
    func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, into value: inout T) -> Bool {
        var a = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.stride)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) } == noErr
    }
    let global = kAudioObjectPropertyScopeGlobal, output = kAudioDevicePropertyScopeOutput
    var device = AudioObjectID(kAudioObjectUnknown)
    guard read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, global, into: &device) else { return (0, "?") }
    var rate = 0.0, latency: UInt32 = 0, safety: UInt32 = 0, buffer: UInt32 = 0, streamLatency: UInt32 = 0
    guard read(device, kAudioDevicePropertyNominalSampleRate, global, into: &rate), rate > 0 else { return (0, "?") }
    _ = read(device, kAudioDevicePropertyLatency, output, into: &latency)
    _ = read(device, kAudioDevicePropertySafetyOffset, output, into: &safety)
    _ = read(device, kAudioDevicePropertyBufferFrameSize, global, into: &buffer)
    var streams = [AudioObjectID](repeating: 0, count: 8)
    var a = address(kAudioDevicePropertyStreams, scope: output)
    var size = UInt32(streams.count * MemoryLayout<AudioObjectID>.stride)
    if AudioObjectGetPropertyData(device, &a, 0, nil, &size, &streams) == noErr, size > 0 {
        _ = read(streams[0], kAudioStreamPropertyLatency, global, into: &streamLatency)
    }
    var name: CFString = "" as CFString
    _ = read(device, kAudioObjectPropertyName, global, into: &name)
    return (Double(latency + safety + buffer + streamLatency) / rate * 1000, name as String)
}

/// Set when the Mac's sound output changes (headphones connected, say): `follow` then starts over,
/// because the new device has a different delay.
var outputChanged = false
func watchOutputDevice() {
    var a = address(kAudioHardwarePropertyDefaultOutputDevice)
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.global()) { _, _ in outputChanged = true }
}

func stopAudio() {
    if let ioProcID {
        AudioDeviceStop(aggregateID, ioProcID)
        AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
    }
    if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
    if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
}

func startAudio() {
    // 1. A tap on every process's output, mixed down to mono, without muting anything.
    let description = CATapDescription()
    description.name = "basstap"
    description.processes = []      // with isExclusive: everything except these (so: everything)
    description.isExclusive = true
    description.isPrivate = true
    description.muteBehavior = .unmuted
    description.isMixdown = true
    description.isMono = true
    description.deviceUID = nil     // the system's default output
    description.stream = 0
    var status = AudioHardwareCreateProcessTap(description, &tapID)
    guard status == kAudioHardwareNoError else { die("couldn't create the audio tap (error \(status)). This needs macOS 14.2 or later.") }

    // 2. A private aggregate device that carries the tap, so there's a device to read from.
    let aggregate: [String: Any] = [
        kAudioAggregateDeviceNameKey: "basstap",
        kAudioAggregateDeviceUIDKey: UUID().uuidString,
        kAudioAggregateDeviceSubDeviceListKey: [] as CFArray,
        kAudioAggregateDeviceMasterSubDeviceKey: 0,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
    ]
    status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
    guard status == kAudioHardwareNoError else { stopAudio(); die("couldn't create the audio device (error \(status)).") }

    var uidAddress = address(kAudioTapPropertyUID)
    var uidSize = UInt32(MemoryLayout<CFString>.stride)
    var tapUID: CFString = "" as CFString
    _ = withUnsafeMutablePointer(to: &tapUID) { AudioObjectGetPropertyData(tapID, &uidAddress, 0, nil, &uidSize, $0) }
    var listAddress = address(kAudioAggregateDevicePropertyTapList)
    let tapArray = [tapUID] as CFArray
    status = withUnsafePointer(to: tapArray) {
        AudioObjectSetPropertyData(aggregateID, &listAddress, 0, nil, UInt32(MemoryLayout<CFArray>.stride), $0)
    }
    guard status == kAudioHardwareNoError else { stopAudio(); die("couldn't attach the tap to the audio device (error \(status)).") }

    // 3. Its format: the device's once it's ready, otherwise the tap's own.
    var format = AudioStreamBasicDescription()
    var got = false
    for _ in 0..<40 where !got {
        var a = address(kAudioDevicePropertyStreamFormat, scope: kAudioDevicePropertyScopeInput)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.stride)
        got = AudioObjectGetPropertyData(aggregateID, &a, 0, nil, &size, &format) == noErr && format.mSampleRate > 0
        if !got { usleep(50_000) }
    }
    if !got {
        var a = address(kAudioTapPropertyFormat)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.stride)
        got = AudioObjectGetPropertyData(tapID, &a, 0, nil, &size, &format) == noErr && format.mSampleRate > 0
    }
    guard got else { stopAudio(); die("couldn't read the audio format.") }
    guard format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else {
        stopAudio(); die("unexpected audio format (not 32-bit float); this prototype only handles float audio.")
    }

    let out = outputDelay()
    let delay = min(2000, delayOption ?? out.ms)
    let a = Analyzer(fs: format.mSampleRate, cutoff: cutoffHz, delayMs: delay, kickRatio: kickSens)
    analyzer = a
    shared.set(Control())
    let why = delayOption == nil ? "to match \(out.name) (change with --delay <ms>)" : "as asked (\(out.name) reports \(Int(out.ms.rounded())) ms)"
    fputs("  holding the haptics back \(Int(delay.rounded())) ms \(why)\n", stderr)

    // 4. Read it. Handles one mono buffer, one interleaved buffer, or one buffer per channel.
    status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inInputData, _, _, _ in
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
        guard list.count > 0, let d0 = list[0].mData else { return }
        let p0 = d0.assumingMemoryBound(to: Float32.self)
        if list.count >= 2, let d1 = list[1].mData {
            let p1 = d1.assumingMemoryBound(to: Float32.self)
            let frames = Int(min(list[0].mDataByteSize, list[1].mDataByteSize)) / 4
            for i in 0..<frames { a.feed(Double(p0[i] + p1[i]) * 0.5) }
        } else {
            let channels = max(1, Int(list[0].mNumberChannels))
            let frames = Int(list[0].mDataByteSize) / (4 * channels)
            if channels == 1 {
                for i in 0..<frames { a.feed(Double(p0[i])) }
            } else {
                for i in 0..<frames { a.feed(Double(p0[i * channels] + p0[i * channels + 1]) * 0.5) }
            }
        }
        a.publish()
    }
    guard status == noErr, ioProcID != nil else { stopAudio(); die("couldn't start reading audio (error \(status)).") }
    status = AudioDeviceStart(aggregateID, ioProcID)
    guard status == noErr else { stopAudio(); die("couldn't start the audio device (error \(status)).") }
    fputs(String(format: "  listening to system audio (%.0f Hz, %ld ch)\n", format.mSampleRate, Int(format.mChannelsPerFrame)), stderr)
}

// MARK: - Following audio (the haptics thread)

func meter(_ c: Control, playing: [(hz: Double, amp: Double)], kick: Bool) {
    let width = 24, filled = Int((min(1, c.level) * Double(width)).rounded())
    let bar = String(repeating: "█", count: filled) + String(repeating: "·", count: width - filled)
    let heard = c.hz > 0 ? String(format: "%3.0f Hz", c.hz) : " -- Hz"
    let played = playing.map { String(format: "%3.0f", $0.hz) }.joined(separator: " ")
        .padding(toLength: 15, withPad: " ", startingAt: 0)
    fputs("\r  bass \(bar)  note \(heard)  motor \(played) Hz  \(kick ? "KICK" : "    ")", stderr)
}

func follow() {
    let gate = 0.25             // below this strength, the motor rests
    var note = 50.0             // the last bass note heard; held while no clear note is coming through
    var seenKicks = 0, kickAt = -10.0
    var lastMeter = 0.0, warned = false
    let began = now()
    var next = mach_absolute_time()
    while !stopRequested && !outputChanged {
        let c = shared.get()
        let t = now()
        let kick = c.kicks != seenKicks && kickLevel > 0
        seenKicks = c.kicks
        if kick { kickAt = t }
        let kickAge = t - kickAt

        // The bass note as the motor plays it (or a fixed pitch). Every tone is a harmonic of the
        // note, so a segment cut to whole periods of the note fits them all.
        if c.hz > 0 { note = c.hz }
        let voiced = fixedPitch.map { [(hz: $0, amp: 1.0)] } ?? voice(note)
        var tones: [(hz: Double, amp: Double)] = []
        var step = segment(fixedPitch ?? note)
        // Around a kick the bass steps back, the way a kick ducks the bassline in the track's own mix:
        // out of the way while the thump plays, then swelling back over the next 100 ms. Without
        // this the thump is lost in a bass that already fills the motor.
        let back = min(1, max(0, (kickAge - kickLength + 0.025) / 0.125))
        let room = kick ? 1 - duck : 1 - duck * (1 - back)
        if c.level >= gate, room > 0.01 { tones = voiced.map { ($0.hz, $0.amp * c.level * room) } }
        if kick {
            // One segment carries the whole thump.
            tones += kickTones().map { ($0.hz, $0.amp * kickLevel) }
            step = kickLength
        }
        let total = tones.reduce(0) { $0 + $1.amp }
        if total > 0.01 {
            play(tones, ms: step * 1000, level: total * gain)
        } else {
            step = 0.004        // resting: check again soon
        }

        if t - lastMeter > 0.08 {
            lastMeter = t
            meter(c, playing: voiced, kick: kickAge < 0.12)
        }
        if !warned, t - began > 5, c.inputPeak == 0 {
            warned = true
            fputs("""
            \n
              No sound has arrived yet. If music is playing right now, macOS is probably blocking the capture:
              open System Settings > Privacy & Security > Screen & System Audio Recording, and under
              "System Audio Recording Only" switch on basstap. Then run it again.
              (\(c.buffers) audio buffers received so far.)
            \n
            """, stderr)
        }

        next += ticks(step)
        let n = mach_absolute_time()
        if n > next + ticks(0.05) { next = n }   // fell behind: don't play catch-up in a burst

        // Wait for this segment to end, or for a kick: a kick doesn't wait for the bass under way.
        let margin = ticks(0.0015)
        while !stopRequested {
            let n = mach_absolute_time()
            if n >= next { break }
            if kickLevel > 0, shared.get().kicks != seenKicks { next = n; break }
            if next - n > margin { usleep(useconds_t(min(0.002, Double(next - n - margin) / ticksPerSecond) * 1e6)) }
        }
    }
}

// MARK: - Main

signal(SIGINT) { _ in stopRequested = true }
signal(SIGTERM) { _ in stopRequested = true }

motor = openMotor(external: useExternal)
motorPointer = Unmanaged.passUnretained(motor! as AnyObject).toOpaque()
pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)

func number(_ index: Int, _ fallback: Double) -> Double {
    guard index < args.count else { return fallback }
    guard let v = Double(args[index]), v > 0 else { die("\"\(args[index])\" isn't a number I can use. See basstap --help.") }
    return v
}

let command = args.first ?? "follow"
switch command {
case "follow":
    requestAudioPermission()
    watchOutputDevice()
    repeat {
        startAudio()
        outputChanged = false
        fputs("  rest your fingers on the trackpad and play something. ctrl-c to stop.\n", stderr)
        follow()
        stopAudio()
        if outputChanged && !stopRequested {
            fputs("\n  the sound output changed; starting again.\n", stderr)
            usleep(700_000)
        }
    } while outputChanged && !stopRequested
case "sweep":
    let from = number(1, 30), to = number(2, 300)
    fputs("  sweeping \(Int(from)) → \(Int(to)) Hz. Note where it feels strongest.\n", stderr)
    sweep(from: from, to: to, seconds: 12)
case "tone":
    guard args.count >= 2 else { die("tone needs a frequency, like: basstap tone 120") }
    tone(number(1, 120), seconds: number(2, 5))
case "rattle":
    let hz = number(1, 50)
    fputs("  playing \(voice(hz).map { String(format: "%.0f", $0.hz) }.joined(separator: " + ")) Hz\n", stderr)
    tone(hz, seconds: number(2, 5), voiced: true)
case "kick":
    let bpm = number(1, 87)
    fputs("  thumping at \(Int(bpm)) bpm. ctrl-c to stop.\n", stderr)
    kicks(bpm: bpm)
case "overlap":
    overlap()
default:
    die("unknown command \"\(command)\". See basstap --help.")
}

fputs("\n", stderr)
if refusals > 0 { fputs(String(format: "  (the motor refused %d segments; strength ceiling settled at %.2f)\n", refusals, ceiling), stderr) }
usleep(120_000)
if let motor { _ = actuatorClose?(motor) }
