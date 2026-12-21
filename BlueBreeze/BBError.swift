//
// Copyright (c) Like Magic e.U. and contributors. All rights reserved.
// Licensed under the MIT license. See LICENSE file in the project root for details.
//

import CoreBluetooth
import Foundation

/// The error type thrown by BlueBreeze's async APIs (connect, disconnect, read, write,
/// subscribe/unsubscribe, discover services, negotiate MTU, ...) on failure, cancellation, or
/// timeout.
///
/// Every error these APIs throw is a `BBError`: errors reported by CoreBluetooth are wrapped, never
/// rethrown as they are. Switch on ``reason`` to react to a specific failure:
/// ```swift
/// do {
///     let data = try await characteristic.read()
/// } catch let error as BBError {
///     switch error.reason {
///     case .timeout: // the peripheral didn't answer in time
///     case .disconnected: // the link is gone, reconnect
///     default: print(error.message)
///     }
/// }
/// ```
public struct BBError: Error {
    /// What went wrong, for branching on programmatically.
    public enum Reason: Equatable, Sendable {
        /// The peripheral didn't complete the operation within its time limit, in seconds.
        /// See ``BBError/timedOut(after:)``.
        case timeout(TimeInterval)

        /// The app ended the operation itself: ``BBDevice/disconnect()`` was called while it was
        /// queued or running. See ``BBError/operationCancelled``.
        case cancelled

        /// The link to the peripheral is gone: it disconnected while the operation was running or
        /// still queued. See ``BBError/disconnected``.
        case disconnected

        /// The ``BBDevice`` owning the characteristic is no longer available.
        /// See ``BBError/deviceUnavailable``.
        case deviceUnavailable

        /// Bluetooth is not available (powered off, etc.); the associated value is the adapter's state.
        /// See ``BBError/bleUnavailable(_:)``.
        case bleUnavailable(BBState)

        /// CoreBluetooth reported that the connection attempt failed.
        /// See ``BBError/connectFailed(_:)``.
        case connectFailed

        /// The peripheral answered with an ATT error; the associated value is its status code
        /// (`CBATTError.Code.rawValue`). Check README.md for known error codes.
        /// See ``BBError/gatt(_:message:)``.
        case gatt(Int)

        /// Any other failure; ``BBError/message`` carries the description.
        case unknown
    }

    /// What went wrong, for branching on programmatically.
    public let reason: Reason

    /// A human-readable description of what went wrong, for logging/display. Don't branch on its
    /// contents as it is not guaranteed to be stable. Switch on ``reason`` instead.
    public let message: String

    private init(reason: Reason, message: String) {
        self.reason = reason
        self.message = message
    }
}

extension BBError {
    /// A generic fallback used where CoreBluetooth reports failure without a more specific error.
    /// Its reason is ``Reason/unknown``.
    public static var unknown: BBError {
        BBError(reason: .unknown, message: "Unknown error")
    }

    /// Thrown to any operation still queued or in flight when ``BBDevice/disconnect()`` cancels
    /// it. Its reason is ``Reason/cancelled``.
    public static var operationCancelled: BBError {
        BBError(reason: .cancelled, message: "Operation cancelled")
    }

    /// Thrown by an operation the peripheral didn't complete within its time limit, in seconds.
    /// Its reason is ``Reason/timeout(_:)``, holding that limit.
    public static func timedOut(after timeout: TimeInterval) -> BBError {
        let seconds = timeout.rounded() == timeout ? String(Int(timeout)) : String(timeout)
        return BBError(reason: .timeout(timeout), message: "Operation timed out after \(seconds) seconds")
    }

    /// Thrown to any operation running or queued when the peripheral disconnects. Its reason is
    /// ``Reason/disconnected``.
    public static var disconnected: BBError {
        BBError(reason: .disconnected, message: "Device disconnected")
    }

    /// Thrown by an operation when its owning ``BBDevice`` is not available. Its reason is
    /// ``Reason/deviceUnavailable``.
    public static var deviceUnavailable: BBError {
        BBError(reason: .deviceUnavailable, message: "Device is no longer available")
    }

    /// Thrown to any operation running or queued when Bluetooth stops being powered on. Its reason
    /// is ``Reason/bleUnavailable(_:)``.
    public static func bleUnavailable(_ state: BBState) -> BBError {
        BBError(reason: .bleUnavailable(state), message: "Bluetooth is no longer powered on (state: \(state))")
    }

    /// Thrown to any operation running or queued when Bluetooth stops being powered on.
    @available(*, deprecated, renamed: "bleUnavailable(_:)")
    public static func notPoweredOn(_ state: BBState) -> BBError {
        bleUnavailable(state)
    }

    /// Thrown when CoreBluetooth reports that the connection attempt failed, carrying its
    /// description. Its reason is ``Reason/connectFailed``.
    public static func connectFailed(_ error: Error?) -> BBError {
        BBError(reason: .connectFailed, message: error?.localizedDescription ?? "Connection failed")
    }

    /// Thrown when the peripheral answers an operation with an ATT error. Its reason is
    /// ``Reason/gatt(_:)`` with the given status code.
    public static func gatt(_ status: Int, message: String) -> BBError {
        BBError(reason: .gatt(status), message: message)
    }
}

// MARK: - Wrapping errors reported by CoreBluetooth

extension BBError {
    /// A ``Reason/disconnected`` error carrying the description of the system error that came with
    /// the disconnection, if there is one.
    static func disconnected(cause error: Error?) -> BBError {
        guard let error else {
            return .disconnected
        }
        return BBError(reason: .disconnected, message: error.localizedDescription)
    }

    /// Returns `error` unchanged if it is already a `BBError`, and otherwise wraps it: a
    /// `CBATTError` becomes ``Reason/gatt(_:)``, a `CBError` reporting link loss becomes
    /// ``Reason/disconnected``, and anything else -- `nil` included -- becomes ``Reason/unknown``.
    static func wrapping(_ error: Error?) -> BBError {
        guard let error else {
            return .unknown
        }

        if let error = error as? BBError {
            return error
        }

        if let error = error as? CBATTError {
            return .gatt(error.code.rawValue, message: error.localizedDescription)
        }

        if let error = error as? CBError, error.code == .peripheralDisconnected || error.code == .connectionTimeout {
            return disconnected(cause: error)
        }

        return BBError(reason: .unknown, message: error.localizedDescription)
    }
}

// MARK: - Known GATT status codes

/// The ATT status codes a peripheral can answer with, carried by ``BBError/Reason/gatt(_:)``.
/// They're defined by the Bluetooth Core Specification (Vol 3, Part F, 3.4.1.1, and the Core
/// Specification Supplement); `0x80`-`0x9F` are left to the peripheral's firmware for its own
/// errors. CoreBluetooth names some of them in `CBATTError.Code`.
/// ```swift
/// if error.reason == .gatt(BBError.GATT_INSUF_AUTHENTICATION) {
///     // pair with the peripheral first
/// }
/// ```
extension BBError {
    /// `0x01`: The attribute handle isn't valid on this peripheral.
    public static let GATT_INVALID_HANDLE = 0x01

    /// `0x02`: The attribute can't be read.
    public static let GATT_READ_NOT_PERMIT = 0x02

    /// `0x03`: The attribute can't be written.
    public static let GATT_WRITE_NOT_PERMIT = 0x03

    /// `0x04`: The request was malformed.
    public static let GATT_INVALID_PDU = 0x04

    /// `0x05`: The attribute needs an authenticated (paired) link.
    public static let GATT_INSUF_AUTHENTICATION = 0x05

    /// `0x06`: The peripheral doesn't support this request.
    public static let GATT_REQ_NOT_SUPPORTED = 0x06

    /// `0x07`: The offset is past the end of the attribute.
    public static let GATT_INVALID_OFFSET = 0x07

    /// `0x08`: The attribute needs authorization.
    public static let GATT_INSUF_AUTHORIZATION = 0x08

    /// `0x09`: Too many prepared writes are queued.
    public static let GATT_PREPARE_Q_FULL = 0x09

    /// `0x0A`: No attribute was found in the requested range.
    public static let GATT_NOT_FOUND = 0x0A

    /// `0x0B`: The attribute can't be read or written in parts.
    public static let GATT_NOT_LONG = 0x0B

    /// `0x0C`: The encryption key is too short.
    public static let GATT_INSUF_KEY_SIZE = 0x0C

    /// `0x0D`: The value has the wrong length for this attribute.
    public static let GATT_INVALID_ATTR_LEN = 0x0D

    /// `0x0E`: The request failed for an unspecified reason.
    public static let GATT_ERR_UNLIKELY = 0x0E

    /// `0x0F`: The attribute needs an encrypted link.
    public static let GATT_INSUF_ENCRYPTION = 0x0F

    /// `0x10`: The attribute type isn't a supported grouping type.
    public static let GATT_UNSUPPORT_GRP_TYPE = 0x10

    /// `0x11`: The peripheral ran out of resources.
    public static let GATT_INSUF_RESOURCE = 0x11

    /// `0x12`: The client's copy of the attribute database is out of date.
    public static let GATT_DATABASE_OUT_OF_SYNC = 0x12

    /// `0x13`: The value isn't allowed for this attribute.
    public static let GATT_VALUE_NOT_ALLOWED = 0x13

    /// `0xFD`: A Client Characteristic Configuration descriptor is improperly configured.
    public static let GATT_CCC_CFG_ERR = 0xFD

    /// `0xFE`: A procedure is already in progress.
    public static let GATT_PRC_IN_PROGRESS = 0xFE

    /// `0xFF`: The value is out of range.
    public static let GATT_OUT_OF_RANGE = 0xFF
}

extension BBError: LocalizedError {
    public var errorDescription: String? { message }
}
