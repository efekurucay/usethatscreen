import CoreGraphics
import Dispatch
import UseThatScreenProtocol

/// Something that delivers fingers to macOS as real touches. Nothing in the default build does;
/// the experimental build adds one (docs/NATIVE-TOUCH.md). Called on the input queue.
public protocol TouchScreen: AnyObject {
    /// Whether a new gesture on this display would be taken now.
    func canStart(on display: CGDirectDisplayID) -> Bool
    /// Whether a gesture already under way can still be delivered.
    func isAlive(on display: CGDirectDisplayID) -> Bool
    func send(_ contacts: [TouchContact], to display: CGDirectDisplayID)
    /// Forgets the fingers of a gesture that ended, whether or not each of them was lifted.
    func forgetFingers(on display: CGDirectDisplayID)
    /// Calls `handler` whenever the user moves the Mac's own pointer, until `owner` passes nil.
    func onPointerMove(_ owner: AnyObject, _ handler: (() -> Void)?)
}

/// Decides, once per gesture, whether fingers go to macOS as native touches or are turned into
/// mouse events. A gesture never changes path half-way.
struct TouchRouter {
    enum Route: Equatable { case native, simulated, discard }

    private var current: Route?

    /// - Parameters:
    ///   - anyDown: whether this contact frame still has a finger on the screen.
    ///   - canStart: native touch would take a new gesture now.
    ///   - isAlive: native touch can still deliver a gesture already under way.
    mutating func route(anyDown: Bool, canStart: () -> Bool, isAlive: () -> Bool) -> Route {
        var route = current ?? (anyDown && canStart() ? .native : .simulated)
        // Lost in the middle of a gesture: ignore the fingers until all of them lift.
        if route == .native, !isAlive() { route = .discard }
        current = anyDown ? route : nil
        return route
    }

    mutating func reset() { current = nil }
}

/// All input queues share one Mac pointer. A losing gesture must lift before it can try again.
final class SimulatedPointer {
    private static let available = DispatchSemaphore(value: 1)
    private var ownsPointer: Bool?

    func perform(anyDown: Bool, _ body: () -> Void) {
        if ownsPointer == nil {
            guard anyDown else { return }
            ownsPointer = Self.available.wait(timeout: .now()) == .success
        }
        if ownsPointer == true { body() }
        if !anyDown { reset() }
    }

    func reset() {
        if ownsPointer == true { Self.available.signal() }
        ownsPointer = nil
    }

    deinit { reset() }
}
