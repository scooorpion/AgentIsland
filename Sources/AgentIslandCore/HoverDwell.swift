import Foundation

public struct HoverDwell {
    private var pending: Bool?
    private var began: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        pending = nil
    }

    public mutating func change(previewing: Bool, pointerInside: Bool, now: TimeInterval) -> Bool? {
        guard previewing != pointerInside else {
            reset()
            return nil
        }
        guard pending == pointerInside else {
            pending = pointerInside
            began = now
            return nil
        }
        let delay = pointerInside ? 0.07 : 0.12
        guard now - began >= delay else { return nil }
        reset()
        return pointerInside
    }
}
