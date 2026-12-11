import Foundation
import WaCore

/// Hands each core result to the main queue; the core's delivery thread is never blocked by host work.
public final class MainQueueListener: ResultListener, @unchecked Sendable {
    private let deliver: @MainActor (CheckResult, UInt64) -> Void

    public init(deliver: @escaping @MainActor (CheckResult, UInt64) -> Void) { self.deliver = deliver }

    public func onResult(result: CheckResult) {
        let callbackAt = Clock.now()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver(result, callbackAt) } }
    }
}

/// Hands each AI result to the main queue; the core's delivery thread is never blocked by host work.
public final class MainQueueAssistListener: AssistListener, @unchecked Sendable {
    private let deliver: @MainActor (AssistResult) -> Void

    public init(deliver: @escaping @MainActor (AssistResult) -> Void) { self.deliver = deliver }

    public func onAssistResult(result: AssistResult) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver(result) } }
    }
}
