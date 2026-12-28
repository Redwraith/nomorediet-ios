import Foundation

/// The accelerations of a wrist that does the sets it is told to (tests, demo, pictures of the watch app).
enum SimulatedSignal {
    struct PlannedSet: Equatable {
        var reps: Int
        var seconds = 3.0
        /// A pause after half of the reps, in seconds.
        var pause = 0.0
        /// How the hand is turned, in radians: every exercise has its own.
        var tilt = 0.0
    }

    /// The whole workout at once, with the sets really in it (start, end, reps).
    static func signal(sets: [PlannedSet], hz: Double, rest: Double, seed: UInt64) -> (samples: [MotionSample], truth: [(start: Double, end: Double, reps: Int)]) {
        var random = SeededRandom(state: seed)
        var angle = 0.2, t = 0.0
        var samples: [MotionSample] = []
        var truth: [(start: Double, end: Double, reps: Int)] = []

        func noise() -> Double {
            let a = Double.random(in: -1...1, using: &random), b = Double.random(in: -1...1, using: &random)
            return (a + b) * 0.015
        }
        func move(_ seconds: Double, walking: Double, tilt: Double = 0, _ shape: (Double) -> Double) {
            let start = t, base = angle
            for k in 1...max(1, Int(seconds * hz)) {
                let s = Double(k) / hz
                t = start + s
                angle = base + shape(s)
                let step = walking * sin(2 * Double.pi * 1.9 * s)
                let y = 0.1, z = cos(angle) + step
                samples.append(MotionSample(t: t, x: sin(angle) + noise(), y: y * cos(tilt) - z * sin(tilt) + noise(), z: y * sin(tilt) + z * cos(tilt) + noise()))
            }
        }
        func pauseBetweenSets() {
            let size = Double.random(in: -0.5...0.5, using: &random)
            let gesture = rest * 0.2
            move(rest * 0.4, walking: 0) { _ in 0 }
            move(gesture, walking: 0.15) { s in size * sin(Double.pi * s / gesture) }
            move(rest * 0.4, walking: 0) { _ in 0 }
        }

        pauseBetweenSets()
        for set in sets {
            let start = t
            for k in 0..<set.reps {
                let late = 1 + 0.25 * Double(max(0, k - set.reps + 3)) / 3     // the last ones slow down
                let seconds = set.seconds * Double.random(in: 0.94...1.06, using: &random) * late
                let size = Double.random(in: 0.95...1.05, using: &random)
                move(seconds, walking: 0, tilt: set.tilt) { s in size * (1 - cos(2 * Double.pi * min(s / seconds, 1))) / 2 }
                if set.pause > 0, k == set.reps / 2 - 1 { move(set.pause, walking: 0, tilt: set.tilt) { _ in 0 } }
            }
            truth.append((start: start, end: t, reps: set.reps))
            pauseBetweenSets()
        }
        return (samples, truth)
    }
}

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
