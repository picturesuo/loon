// Scratch, never committed: how long each step of the list motion takes.
import AppKit
@MainActor enum MotionClock {
    static var off = false
    static var last = CACurrentMediaTime()
    static var spent: [String: Double] = [:]
    static func start() { last = CACurrentMediaTime() }
    static func mark(_ name: String) { let now = CACurrentMediaTime(); spent[name, default: 0] += (now - last) * 1000; last = now }
}
