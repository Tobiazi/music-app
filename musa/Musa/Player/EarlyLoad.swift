import Foundation

/// Loads a value on another thread from the start of the launch, for the
/// place that needs it a moment later.
final class EarlyLoad<Value>: @unchecked Sendable {
    /// Written before `done` lets anyone read it.
    private var value: Value?
    private let done = DispatchGroup()

    init(_ load: @escaping @Sendable () -> Value?) {
        DispatchQueue.global(qos: .userInteractive).async(group: done) { self.value = load() }
    }

    /// The value, after waiting for it if it's still loading.
    func wait() -> Value? {
        done.wait()
        return value
    }
}
