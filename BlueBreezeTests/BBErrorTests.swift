//
// Copyright (c) Like Magic e.U. and contributors. All rights reserved.
// Licensed under the MIT license. See LICENSE file in the project root for details.
//

import Testing
import CoreBluetooth
import Foundation

@testable import BlueBreeze

/// A minimal operation whose continuation is completed directly, to observe what `completeError`
/// turns an error into.
private final class TestOperation: BBOperation<Void> {
    override func execute(_ centralManager: CBCentralManagerProtocol) { }
}

private struct ForeignError: LocalizedError {
    var errorDescription: String? { "something foreign" }
}

struct BBErrorTests {
    private func failure(completingWith error: Error?) async -> BBError? {
        let operation = TestOperation(peripheral: MockCBPeripheral())

        do {
            try await withCheckedThrowingContinuation { (continuation: BBContinuation<Void>) in
                operation.continuation = continuation
                operation.completeError(error)
            }
        } catch let error as BBError {
            return error
        } catch {
            Issue.record("Expected a BBError, got \(type(of: error))")
        }
        return nil
    }

    @Test func completeErrorWrapsAnATTErrorAsGattWithItsStatusCode() async throws {
        let systemError = CBATTError(.insufficientAuthentication)

        let error = try #require(await failure(completingWith: systemError))

        #expect(error.reason == .gatt(5))
        #expect(error.message == systemError.localizedDescription)
    }

    @Test func completeErrorWrapsAnATTErrorBridgedThroughNSError() async throws {
        let systemError = NSError(domain: CBATTErrorDomain, code: CBATTError.Code.writeNotPermitted.rawValue)

        let error = try #require(await failure(completingWith: systemError))

        #expect(error.reason == .gatt(3))
    }

    @Test func completeErrorWrapsPeripheralDisconnectedAsDisconnected() async throws {
        let systemError = CBError(.peripheralDisconnected)

        let error = try #require(await failure(completingWith: systemError))

        #expect(error.reason == .disconnected)
        #expect(error.message == systemError.localizedDescription)
    }

    @Test func completeErrorWrapsConnectionTimeoutAsDisconnected() async throws {
        let error = try #require(await failure(completingWith: CBError(.connectionTimeout)))

        #expect(error.reason == .disconnected)
    }

    @Test func completeErrorWrapsAnyOtherCoreBluetoothErrorAsUnknownWithItsDescription() async throws {
        let systemError = CBError(.operationNotSupported)

        let error = try #require(await failure(completingWith: systemError))

        #expect(error.reason == .unknown)
        #expect(error.message == systemError.localizedDescription)
    }

    @Test func completeErrorWrapsAForeignErrorAsUnknownWithItsDescription() async throws {
        let error = try #require(await failure(completingWith: ForeignError()))

        #expect(error.reason == .unknown)
        #expect(error.message == "something foreign")
    }

    @Test func completeErrorWithoutAnErrorFailsAsUnknown() async throws {
        let error = try #require(await failure(completingWith: nil))

        #expect(error.reason == .unknown)
        #expect(error.message == BBError.unknown.message)
    }

    @Test func completeErrorPassesABBErrorThrough() async throws {
        let error = try #require(await failure(completingWith: BBError.timedOut(after: 5)))

        #expect(error.reason == .timeout(5))
    }

    @Test func factoriesCarryTheirReasons() {
        #expect(BBError.unknown.reason == .unknown)
        #expect(BBError.operationCancelled.reason == .cancelled)
        #expect(BBError.disconnected.reason == .disconnected)
        #expect(BBError.deviceUnavailable.reason == .deviceUnavailable)
        #expect(BBError.bleUnavailable(.unauthorized).reason == .bleUnavailable(.unauthorized))
        #expect(BBError.connectFailed(nil).reason == .connectFailed)
        #expect(BBError.connectFailed(ForeignError()).message == "something foreign")
        #expect(BBError.gatt(14, message: "unlikely").reason == .gatt(14))
        #expect(BBError.timedOut(after: 5).reason == .timeout(5))
    }

    @available(*, deprecated)
    @Test func deprecatedNotPoweredOnStillBuildsABleUnavailableError() {
        let error = BBError.notPoweredOn(.poweredOff)

        #expect(error.reason == .bleUnavailable(.poweredOff))
        #expect(error.message == BBError.bleUnavailable(.poweredOff).message)
    }

    @Test func gattStatusConstantsMatchCoreBluetoothsATTErrorCodes() {
        #expect(BBError.GATT_INVALID_HANDLE == CBATTError.Code.invalidHandle.rawValue)
        #expect(BBError.GATT_READ_NOT_PERMIT == CBATTError.Code.readNotPermitted.rawValue)
        #expect(BBError.GATT_WRITE_NOT_PERMIT == CBATTError.Code.writeNotPermitted.rawValue)
        #expect(BBError.GATT_INVALID_PDU == CBATTError.Code.invalidPdu.rawValue)
        #expect(BBError.GATT_INSUF_AUTHENTICATION == CBATTError.Code.insufficientAuthentication.rawValue)
        #expect(BBError.GATT_REQ_NOT_SUPPORTED == CBATTError.Code.requestNotSupported.rawValue)
        #expect(BBError.GATT_INVALID_OFFSET == CBATTError.Code.invalidOffset.rawValue)
        #expect(BBError.GATT_INSUF_AUTHORIZATION == CBATTError.Code.insufficientAuthorization.rawValue)
        #expect(BBError.GATT_PREPARE_Q_FULL == CBATTError.Code.prepareQueueFull.rawValue)
        #expect(BBError.GATT_NOT_FOUND == CBATTError.Code.attributeNotFound.rawValue)
        #expect(BBError.GATT_NOT_LONG == CBATTError.Code.attributeNotLong.rawValue)
        #expect(BBError.GATT_INSUF_KEY_SIZE == CBATTError.Code.insufficientEncryptionKeySize.rawValue)
        #expect(BBError.GATT_INVALID_ATTR_LEN == CBATTError.Code.invalidAttributeValueLength.rawValue)
        #expect(BBError.GATT_ERR_UNLIKELY == CBATTError.Code.unlikelyError.rawValue)
        #expect(BBError.GATT_INSUF_ENCRYPTION == CBATTError.Code.insufficientEncryption.rawValue)
        #expect(BBError.GATT_UNSUPPORT_GRP_TYPE == CBATTError.Code.unsupportedGroupType.rawValue)
        #expect(BBError.GATT_INSUF_RESOURCE == CBATTError.Code.insufficientResources.rawValue)
    }

    @Test func aWrappedATTErrorMatchesItsGattStatusConstant() async throws {
        let error = try #require(await failure(completingWith: CBATTError(.readNotPermitted)))

        #expect(error.reason == .gatt(BBError.GATT_READ_NOT_PERMIT))
    }
}
