//
// Copyright (c) Like Magic e.U. and contributors. All rights reserved.
// Licensed under the MIT license. See LICENSE file in the project root for details.
//

import Testing
import CoreBluetooth
@testable import BlueBreeze

/// A minimal operation used to drive `BBOperationQueue` directly, without needing any of the
/// real operations' CoreBluetooth-specific logic.
private final class TestOperation: BBOperation<Void> {
    private(set) var executeCallCount = 0
    var onExecute: (() -> Void)?
    var customTimeOut: TimeInterval = 5

    override func execute(_ centralManager: CBCentralManagerProtocol) {
        executeCallCount += 1
        onExecute?()
    }

    override var timeOut: TimeInterval {
        customTimeOut
    }

    // Repurposed as a manually-triggerable completion hook -- unlike calling `completeSuccess`
    // directly, going through `BBOperationQueue.centralManager(_:didConnect:)` also makes the
    // queue check whether the next operation can now start.
    override func centralManager(_ central: CBCentralManagerProtocol, didConnect peripheral: CBPeripheralProtocol) {
        completeSuccess(())
    }
}

struct BBOperationQueueTests {
    @Test func centralManagerDidUpdateStateFailsWithADescriptiveMessageWhenNotPoweredOn() async throws {
        let central = MockCBCentralManager()
        central.state = .poweredOff
        let operation = TestOperation(peripheral: MockCBPeripheral())

        do {
            try await withCheckedThrowingContinuation { (continuation: BBContinuation<Void>) in
                operation.continuation = continuation
                operation.centralManagerDidUpdateState(central)
            }
            Issue.record("Expected an error")
        } catch let error as BBError {
            // Previously this was always "Unknown error", giving no hint what actually happened.
            #expect(error.reason == .bleUnavailable(.poweredOff))
            #expect(error.message.contains("poweredOff"))
        }
    }

    @Test func operationsRunOneAtATimeInOrder() async throws {
        let queue = BBOperationQueue(centralManager: MockCBCentralManager(), queue: .main)

        let first = TestOperation(peripheral: MockCBPeripheral())
        let second = TestOperation(peripheral: MockCBPeripheral())
        second.onExecute = { second.completeSuccess(()) }

        async let firstResult: Void = queue.operationEnqueue(first)

        // Give the first operation's enqueue a chance to actually run before enqueueing the second.
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(first.executeCallCount == 1)

        async let secondResult: Void = queue.operationEnqueue(second)
        try await Task.sleep(nanoseconds: 20_000_000)

        // The second operation must not start until the first completes.
        #expect(second.executeCallCount == 0)

        // Complete `first` through the queue (not directly) so it also re-checks whether the
        // next operation can now start -- mirroring how real completion always flows through one
        // of BBOperationQueue's forwarding methods.
        queue.centralManager(MockCBCentralManager(), didConnect: MockCBPeripheral())

        _ = try await (firstResult, secondResult)
        #expect(second.executeCallCount == 1)
    }

    @Test func anOperationThatNeverCompletesTimesOutAndAdvancesTheQueue() async throws {
        let queue = BBOperationQueue(centralManager: MockCBCentralManager(), queue: .main)

        let first = TestOperation(peripheral: MockCBPeripheral())
        first.customTimeOut = 0.05

        let second = TestOperation(peripheral: MockCBPeripheral())
        second.onExecute = { second.completeSuccess(()) }

        async let firstResult: Void = queue.operationEnqueue(first)
        async let secondResult: Void = queue.operationEnqueue(second)

        do {
            try await firstResult
            Issue.record("Expected the timed-out operation to throw")
        } catch let error as BBError {
            // A timeout, distinguishable from a cancellation without matching the message.
            #expect(error.reason == .timeout(0.05))
            #expect(error.message == "Operation timed out after 0.05 seconds")
        }

        try await secondResult
        #expect(second.executeCallCount == 1)
    }

    @Test func cancelAllCancelsTheCurrentOperationAndDrainsTheQueue() async throws {
        let queue = BBOperationQueue(centralManager: MockCBCentralManager(), queue: .main)

        // Neither operation completes on its own -- cancelAll() must be what unblocks them,
        // instead of them being left to their own 5-second timeouts.
        let first = TestOperation(peripheral: MockCBPeripheral())
        let second = TestOperation(peripheral: MockCBPeripheral())

        async let firstResult: Void = queue.operationEnqueue(first)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(first.executeCallCount == 1)

        async let secondResult: Void = queue.operationEnqueue(second)
        try await Task.sleep(nanoseconds: 20_000_000)

        queue.cancelAll(error: .operationCancelled)

        do {
            try await firstResult
            Issue.record("Expected the cancelled current operation to throw")
        } catch let error as BBError {
            #expect(error.reason == .cancelled)
        }

        do {
            try await secondResult
            Issue.record("Expected the discarded queued operation to throw")
        } catch let error as BBError {
            #expect(error.reason == .cancelled)
        }

        // The queued operation was discarded outright -- it never got a chance to run.
        #expect(second.executeCallCount == 0)
    }

    @Test func timedOutErrorReportsItsLimitAndFormatsWholeSecondsWithoutFraction() {
        let error = BBError.timedOut(after: 5)

        #expect(error.reason == .timeout(5))
        #expect(error.message == "Operation timed out after 5 seconds")
    }

    @Test func cancelQueuedFailsQueuedOperationsWithTheGivenErrorAndLeavesTheCurrentOneRunning() async throws {
        let queue = BBOperationQueue(centralManager: MockCBCentralManager(), queue: .main)

        let first = TestOperation(peripheral: MockCBPeripheral())
        let second = TestOperation(peripheral: MockCBPeripheral())

        async let firstResult: Void = queue.operationEnqueue(first)
        try await Task.sleep(nanoseconds: 20_000_000)

        async let secondResult: Void = queue.operationEnqueue(second)
        try await Task.sleep(nanoseconds: 20_000_000)

        queue.cancelQueued(error: .disconnected)

        do {
            try await secondResult
            Issue.record("Expected the discarded queued operation to throw")
        } catch let error as BBError {
            #expect(error.reason == .disconnected)
        }

        #expect(!first.isCompleted)
        queue.centralManager(MockCBCentralManager(), didConnect: MockCBPeripheral())
        try await firstResult
        #expect(second.executeCallCount == 0)
    }

    @Test func operationCompletingSynchronouslyLetsTheNextOneStartImmediately() async throws {
        let queue = BBOperationQueue(centralManager: MockCBCentralManager(), queue: .main)

        let first = TestOperation(peripheral: MockCBPeripheral())
        first.onExecute = { first.completeSuccess(()) }

        let second = TestOperation(peripheral: MockCBPeripheral())
        second.onExecute = { second.completeSuccess(()) }

        try await queue.operationEnqueue(first)
        try await queue.operationEnqueue(second)

        #expect(first.executeCallCount == 1)
        #expect(second.executeCallCount == 1)
    }
}
