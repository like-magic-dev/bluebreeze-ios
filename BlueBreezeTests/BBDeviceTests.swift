//
// Copyright (c) Like Magic e.U. and contributors. All rights reserved.
// Licensed under the MIT license. See LICENSE file in the project root for details.
//

import Testing
import CoreBluetooth
import Combine

@preconcurrency @testable import BlueBreeze

struct BBDeviceTests {
    @Test func connectSucceeds() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        // Simulate CoreBluetooth completing the connection synchronously, as if it had already
        // happened by the time `connect(_:)` returns.
        central.onConnect = { connectedPeripheral in
            device.centralManager(central, didConnect: connectedPeripheral)
        }

        try await device.connect()

        #expect(device.connectionStatus.value == .connected)
        #expect(central.connectedPeripherals.count == 1)
    }

    @Test func connectFailsWhenCoreBluetoothReportsFailure() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        central.onConnect = { connectedPeripheral in
            device.centralManager(central, didFailToConnect: connectedPeripheral, error: NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "nope"]))
        }

        do {
            try await device.connect()
            Issue.record("Expected the failed connect to throw")
        } catch let error as BBError {
            #expect(error.reason == .connectFailed)
            #expect(error.message == "nope")
        }

        #expect(device.connectionStatus.value == .disconnected)
    }

    @Test func disconnectSucceeds() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        central.onCancelPeripheralConnection = { disconnectedPeripheral in
            device.centralManager(central, didDisconnectPeripheral: disconnectedPeripheral, error: nil)
        }

        try await device.disconnect()

        #expect(device.connectionStatus.value == .disconnected)
        #expect(central.cancelledPeripherals.count == 1)
    }

    @Test func disconnectCancelsAnInFlightOperationInsteadOfQueueingBehindIt() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        // No `onDiscoverServices` hook -- discovery never completes on its own, simulating a
        // peripheral that's stopped responding mid-operation.
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        central.onCancelPeripheralConnection = { disconnectedPeripheral in
            device.centralManager(central, didDisconnectPeripheral: disconnectedPeripheral, error: nil)
        }

        async let discoverResult: Void = device.discoverServices()
        try await Task.sleep(nanoseconds: 20_000_000)

        // Without the fast-cancel path, this would queue behind the wedged discoverServices()
        // call and only resolve after its 5-second timeout.
        try await device.disconnect()

        #expect(device.connectionStatus.value == .disconnected)

        do {
            try await discoverResult
            Issue.record("Expected the cancelled discoverServices() to throw")
        } catch let error as BBError {
            // Expected: cancelled by disconnect() jumping the queue.
            #expect(error.reason == .cancelled)
        }
    }

    @Test func poweringOffFailsRunningAndQueuedOperationsAsBleUnavailable() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        // No `onDiscoverServices` hook, so the first call never completes and the second sits
        // queued behind it.
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        async let firstResult: Void = device.discoverServices()
        try await Task.sleep(nanoseconds: 20_000_000)

        async let secondResult: Void = device.discoverServices()
        try await Task.sleep(nanoseconds: 20_000_000)

        central.state = .poweredOff
        device.centralManagerDidUpdateState(central)

        do {
            try await firstResult
            Issue.record("Expected the in-flight discoverServices() to throw")
        } catch let error as BBError {
            // Expected: resolved via the normal delegate-callback forwarding after power off.
            #expect(error.reason == .bleUnavailable(.poweredOff))
        }

        do {
            try await secondResult
            Issue.record("Expected the queued discoverServices() to throw")
        } catch let error as BBError {
            // Expected: discarded by connectionLost()'s cancelQueued().
            #expect(error.reason == .bleUnavailable(.poweredOff))
        }
    }

    @Test func linkLossFailsRunningAndQueuedOperationsAsDisconnected() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        // No `onDiscoverServices` hook, so the first call never completes and the second sits
        // queued behind it.
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        async let firstResult: Void = device.discoverServices()
        try await Task.sleep(nanoseconds: 20_000_000)

        async let secondResult: Void = device.discoverServices()
        try await Task.sleep(nanoseconds: 20_000_000)

        let systemError = CBError(.peripheralDisconnected)
        device.centralManager(central, didDisconnectPeripheral: peripheral, error: systemError)

        do {
            try await firstResult
            Issue.record("Expected the in-flight discoverServices() to throw")
        } catch let error as BBError {
            // The running operation keeps the system's description of the link loss.
            #expect(error.reason == .disconnected)
            #expect(error.message == systemError.localizedDescription)
        }

        do {
            try await secondResult
            Issue.record("Expected the queued discoverServices() to throw")
        } catch let error as BBError {
            // No longer reported as a cancellation: the app didn't end it, the link did.
            #expect(error.reason == .disconnected)
        }

        #expect(device.connectionStatus.value == .disconnected)
    }

    @Test func linkLossWithoutASystemErrorStillFailsTheRunningOperationAsDisconnected() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        async let result: Void = device.discoverServices()
        try await Task.sleep(nanoseconds: 20_000_000)

        device.centralManager(central, didDisconnectPeripheral: peripheral, timestamp: 0, isReconnecting: false, error: nil)

        do {
            try await result
            Issue.record("Expected the in-flight discoverServices() to throw")
        } catch let error as BBError {
            #expect(error.reason == .disconnected)
            #expect(error.message == BBError.disconnected.message)
        }
    }

    @Test func disconnectStillSucceedsWhenThePeripheralReportsTheDisconnection() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        // The requested disconnection arrives through the same callback as a link loss, but
        // BBOperationDisconnect treats it as its success.
        central.onCancelPeripheralConnection = { disconnectedPeripheral in
            device.centralManager(central, didDisconnectPeripheral: disconnectedPeripheral, timestamp: 0, isReconnecting: false, error: nil)
        }

        try await device.disconnect()

        #expect(device.connectionStatus.value == .disconnected)
    }

    @Test func readFailingWithAnATTErrorThrowsAGattErrorWithItsCode() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        let mockCharacteristic = MockCBCharacteristic(uuid: CBUUID(string: "AAAA"))
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)
        let characteristic = BBCharacteristic(
            peripheral: peripheral,
            characteristic: mockCharacteristic,
            operationQueue: device.operationQueueManager
        )

        peripheral.onReadValue = { readCharacteristic in
            DispatchQueue.main.async {
                device.operationQueueManager.peripheral(peripheral, didUpdateValueFor: readCharacteristic, error: CBATTError(.readNotPermitted))
            }
        }

        do {
            _ = try await characteristic.read()
            Issue.record("Expected the read to throw")
        } catch let error as BBError {
            #expect(error.reason == .gatt(CBATTError.Code.readNotPermitted.rawValue))
            #expect(error.reason == .gatt(2))
        }
    }

    @Test func connectShortCircuitsWhenAlreadyConnected() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .connected
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        // No `onConnect` hook: if `connect()` enqueued the operation it would time out after 5s.
        try await device.connect()

        #expect(device.connectionStatus.value == .connected)
        #expect(central.connectedPeripherals.isEmpty)
    }

    @Test func disconnectShortCircuitsWhenAlreadyDisconnected() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.state = .disconnected
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        try await device.disconnect()

        #expect(device.connectionStatus.value == .disconnected)
        #expect(central.cancelledPeripherals.isEmpty)
    }

    @Test func discoverServicesPopulatesServicesAndCharacteristics() async throws {
        let characteristic = MockCBCharacteristic(uuid: CBUUID(string: "AAAA"))
        let service = MockCBService(uuid: CBUUID(string: "BBBB"), characteristics_: [characteristic])

        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.services_ = [service]

        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        peripheral.onDiscoverServices = {
            device.peripheral(peripheral, didDiscoverServices: nil)
        }
        // Deferred to the next run loop turn, like a real CoreBluetooth callback: the discovery
        // handler that triggers this is itself invoked from within BBOperationQueue's lock, and
        // that lock isn't reentrant -- firing this synchronously would deadlock.
        peripheral.onDiscoverCharacteristics = { discoveredService in
            DispatchQueue.main.async {
                device.peripheral(peripheral, didDiscoverCharacteristicsFor: discoveredService, error: nil)
            }
        }

        try await device.discoverServices()

        let discoveredService = try #require(device.services.value.first(where: { $0.uuid == service.uuid }))
        #expect(discoveredService.characteristics.count == 1)
        #expect(discoveredService.characteristics.first?.uuid == characteristic.uuid)
        #expect(peripheral.discoverCharacteristicsCalls.count == 1)
    }

    @Test func discoverServicesCompletesImmediatelyWhenThereAreNoServices() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.services_ = []

        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        peripheral.onDiscoverServices = {
            device.peripheral(peripheral, didDiscoverServices: nil)
        }

        try await device.discoverServices()

        #expect(device.services.value.isEmpty)
        #expect(peripheral.discoverCharacteristicsCalls.isEmpty)
    }

    @Test func negotiateMTUUpdatesMTUFromMaximumWriteValueLength() async throws {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        peripheral.maximumWriteValueLengthWithResponse = 100
        peripheral.maximumWriteValueLengthWithoutResponse = 50

        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        try await device.negotiateMTU()

        // The smaller of the two write-length limits, plus the 3-byte ATT header.
        #expect(device.mtu.value == 53)
    }

    @Test func osInitiatedReconnectUpdatesConnectionStatus() {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        // Link loss, then CoreBluetooth reconnects on its own -- no `connect()` call, so no
        // operation is in flight to observe the `didConnect`.
        device.centralManager(central, didDisconnectPeripheral: peripheral, error: nil)
        #expect(device.connectionStatus.value == .disconnected)

        device.centralManager(central, didConnect: peripheral)
        #expect(device.connectionStatus.value == .connected)
    }

    @Test func poweringOffResetsServicesAndConnectionStatus() {
        let central = MockCBCentralManager()
        let peripheral = MockCBPeripheral()
        let device = BBDevice(centralManager: central, peripheral: peripheral, queue: .main)

        device.connectionStatus.value = .connected

        central.state = .poweredOff
        device.centralManagerDidUpdateState(central)

        #expect(device.connectionStatus.value == .disconnected)
        #expect(device.services.value.isEmpty)
    }
}
