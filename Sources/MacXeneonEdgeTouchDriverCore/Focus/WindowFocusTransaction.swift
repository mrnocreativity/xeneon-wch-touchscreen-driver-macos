import CoreGraphics
import Foundation

/// Queue-confined focus ownership and bounded activation, independent of AX.
final class WindowFocusTransaction<Window: Equatable> {
    private enum PreparedTarget {
        case activatable(Window)
        case nonActivating(expectedFocus: Window?)
    }

    private let focusedWindow: () -> Window?
    private let windowAtPoint: (CGPoint) -> Window?
    private let requiresActivation: (Window) -> Bool
    private let activate: (Window) -> Void
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let now: () -> TimeInterval
    private let timeout: TimeInterval
    private var generation: UInt64 = 0
    private var captured: Window?
    private var target: PreparedTarget?
    private var initialFocus: Window?

    init(
        focusedWindow: @escaping () -> Window?,
        windowAtPoint: @escaping (CGPoint) -> Window?,
        requiresActivation: @escaping (Window) -> Bool = { _ in true },
        activate: @escaping (Window) -> Void,
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        timeout: TimeInterval = 0.25
    ) {
        self.focusedWindow = focusedWindow
        self.windowAtPoint = windowAtPoint
        self.requiresActivation = requiresActivation
        self.activate = activate
        self.schedule = schedule
        self.now = now
        self.timeout = timeout
    }

    func capture(inheriting previous: WindowFocusTransaction<Window>? = nil) {
        let inherited = previous?.ownsFocus() == true ? previous?.captured : nil
        previous?.discard()
        cancelPreparation()
        initialFocus = focusedWindow()
        captured = inherited ?? initialFocus
        target = nil
    }

    func prepare(at point: CGPoint, completion: @escaping (Bool) -> Void) {
        cancelPreparation()
        let originalFocus = focusedWindow()
        // A continuation must not reclaim focus after the user changes windows.
        if target != nil, !ownsFocus(current: originalFocus) {
            completion(false)
            return
        }
        if target == nil, let initialFocus, originalFocus != initialFocus {
            completion(false)
            return
        }
        guard let resolved = windowAtPoint(point) else {
            completion(false)
            return
        }
        if !requiresActivation(resolved) {
            target = .nonActivating(expectedFocus: originalFocus)
            completion(true)
            return
        }
        target = .activatable(resolved)
        if originalFocus == resolved {
            completion(true)
            return
        }
        let attempt = generation
        let deadline = now() + timeout
        activate(resolved)

        func poll() {
            guard self.generation == attempt else { return }
            let current = self.focusedWindow()
            if self.now() >= deadline {
                completion(false)
            } else if current == resolved {
                completion(self.windowAtPoint(point) == resolved)
            } else if current != nil && current != originalFocus {
                completion(false)
            } else {
                self.schedule(0.01, poll)
            }
        }
        // Let native activation notifications run before delivering mouse input.
        schedule(0.015, poll)
    }

    func ownsFocus() -> Bool {
        ownsFocus(current: focusedWindow())
    }

    private func ownsFocus(current: Window?) -> Bool {
        switch target {
        case .activatable(let window): current == window
        case .nonActivating(let expectedFocus): current == expectedFocus
        case nil: false
        }
    }

    func cancelPreparation() { generation &+= 1 }

    func restore(onFailure: @escaping () -> Void = {}) {
        cancelPreparation()
        let previous = captured
        let shouldRestore = ownsFocus()
        captured = nil
        target = nil
        initialFocus = nil
        if shouldRestore, let previous, focusedWindow() != previous {
            let attempt = generation
            let beforeRestore = focusedWindow()
            let deadline = now() + timeout
            activate(previous)
            func poll() {
                guard self.generation == attempt else { return }
                let current = self.focusedWindow()
                if current == previous { return }
                if self.now() >= deadline || (current != nil && current != beforeRestore) {
                    onFailure()
                } else {
                    self.schedule(0.01, poll)
                }
            }
            schedule(0.015, poll)
        }
    }

    func discard() {
        cancelPreparation()
        captured = nil
        target = nil
        initialFocus = nil
    }
}
