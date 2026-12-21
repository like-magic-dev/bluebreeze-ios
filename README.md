# BlueBreeze iOS

[![Swift Package Manager](https://img.shields.io/badge/SPM-compatible-brightgreen.svg)](https://swift.org/package-manager/)
[![CocoaPods](https://img.shields.io/cocoapods/v/BlueBreeze.svg)](https://cocoapods.org/pods/BlueBreeze)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-iOS%20%7C%20macOS%20%7C%20watchOS-lightgrey.svg)](Package.swift)

BlueBreeze is a modern Bluetooth LE library for iOS, macOS, and watchOS, built on Combine for all
data streams. It wraps CoreBluetooth's callback-based API with `async`/`await` operations and
serial per-device request queuing, so you don't have to hand-write connection state machines or
worry about overlapping BLE requests.

- **Combine-first** -- every piece of state (adapter power, authorization, discovered devices,
  connection status, characteristic data, ...) is a `BBObservable`: read its current `value`,
  subscribe to its `values` publisher (the current value, then new ones), or only to its
  `updates`.
- **`async`/`await` operations** -- connect, discover services, read, write, and
  subscribe/unsubscribe are all `async throws` calls with a built-in 5 second timeout, instead of
  delegate callbacks you have to correlate yourself. Every failure throws a `BBError` with a
  typed `reason` -- see [Errors](#errors).
- **Automatic per-device request queuing** -- operations on the same device are serialized in call
  order; you can fire off several `await`s without worrying about CoreBluetooth's "one request at
  a time" limitations.
- **Bluetooth SIG assigned numbers built in** -- known company IDs, service UUIDs, and
  characteristic UUIDs are bundled and looked up for you (see `Tools/fetch_known_uuids.py`).

## Installation

### Swift Package Manager

Add BlueBreeze as a dependency in your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/like-magic-dev/bluebreeze-ios.git", from: "1.1.0"),
]
```

Or, in Xcode: **File > Add Package Dependencies...** and enter the repository URL above.

### CocoaPods

```ruby
pod 'BlueBreeze'
```

## Requirements

- iOS 13+, macOS 10.15+, or watchOS 6+
- Swift 5.6+ (to build the package; DocC generation requires this via `swift-docc-plugin`)
- Add `NSBluetoothAlwaysUsageDescription` to your app's `Info.plist` (required by iOS for any app
  that uses Bluetooth)

## Quick start

```swift
import BlueBreeze
import Combine

let manager = BBManager()
var cancellables = Set<AnyCancellable>()

// Observe adapter state and start scanning once it's ready
manager.state.values
    .sink { state in
        if state == .poweredOn {
            manager.scanStart()
        }
    }
    .store(in: &cancellables)

// Observe scan results
manager.scanResults
    .sink { result in
        print(result.name ?? "Unknown device", result.rssi)
    }
    .store(in: &cancellables)

// Connect, discover, and talk to a device
Task {
    guard let device = manager.devices.value.values.first else { return }

    try await device.connect()
    try await device.discoverServices()

    for service in device.services.value {
        for characteristic in service.characteristics where characteristic.properties.contains(.read) {
            let data = try await characteristic.read()
            print(characteristic.uuid, data ?? Data())
        }
    }

    try await device.disconnect()
}
```

### Observing state

Every piece of state is a `BBObservable`, which you can query in three ways:

```swift
characteristic.data.value                      // the current value
characteristic.data.values.sink { data in }    // the current value, then new values
characteristic.data.updates.sink { data in }   // only values that arrive from now on
```

For example, to receive notifications:

```swift
characteristic.data.updates
    .sink { data in
        print(characteristic.uuid, data ?? Data())
    }
    .store(in: &cancellables)
try await characteristic.subscribe()
```

See [`BlueBreezeExample`](BlueBreezeExample) for a full SwiftUI app built on top of BlueBreeze, and
[`ARCHITECTURE.md`](ARCHITECTURE.md) for how scanning, connecting, and the operation queue fit
together.

## Errors

Every `async throws` API in BlueBreeze -- `connect()`, `disconnect()`, `discoverServices()`,
`negotiateMTU()`, and `read()`, `write(_:withResponse:)`, `subscribe()` and `unsubscribe()` on a
characteristic -- throws a `BBError`, never another error type. Its `reason` (a `BBError.Reason`) says
what went wrong, and its `message` describes it for logging or display. Switch on `reason` rather
than matching `message`, whose wording is not guaranteed to be stable.

| Reason | Data | Thrown when | What you can do |
| --- | --- | --- | --- |
| `.timeout` | time limit in seconds | The peripheral didn't complete the operation within its time limit. | Usually transient or out of range: retry, or check `connectionStatus`. |
| `.cancelled` | - | You called `disconnect()` while the operation was queued or running. | Nothing to recover: your app ended it. |
| `.disconnected` | - | The peripheral disconnected while the operation was running or still queued. | The link is lost: `connect()` again, then retry. |
| `.deviceUnavailable` | - | The `BBDevice` owning the characteristic no longer exists. | Get the device again from `BBManager.devices` or a scan. |
| `.bleUnavailable` | the adapter's `BBState` | Bluetooth is not powered on (off, unauthorized, resetting, ...), including when it turns off mid-operation. | Ask the user to turn Bluetooth on or grant access; watch `BBManager.state` before retrying. |
| `.connectFailed` | - | CoreBluetooth reported that `connect()` couldn't establish the connection. | Retry `connect()`; `message` carries the system's reason. |
| `.gatt` | ATT status code (`Int`) | The peripheral rejected the request with an ATT error, e.g. `2` read not permitted, `5` insufficient authentication. | Depends on the code: fix the request, or pair/authenticate first. |
| `.unknown` | - | Any other failure. | Log `message`. |

Errors reported by CoreBluetooth are wrapped, never rethrown as they are: a `CBATTError` becomes
`.gatt` with its code (`CBATTError.Code.rawValue`, see [GATT status codes](#gatt-status-codes)),
`CBError.peripheralDisconnected` and `CBError.connectionTimeout` become `.disconnected`, and
anything else becomes `.unknown`. In each case `message` is the system's description.

```swift
do {
    let data = try await characteristic.read()
} catch let error as BBError {
    switch error.reason {
    case .timeout(let seconds):
        print("No answer within \(seconds) s, retrying")
    case .disconnected:
        try await device.connect()
    case .cancelled:
        break // we called disconnect() ourselves
    case .gatt(let status):
        print("Rejected by the peripheral, ATT status \(status)")
    default:
        print(error.message)
    }
}
```

`BBError.notPoweredOn(_:)` is deprecated: use `BBError.bleUnavailable(_:)`, which builds the same
`.bleUnavailable` error.

### GATT status codes

`.gatt` carries the ATT status code the peripheral answered with. Each code below has a constant
on `BBError` and CoreBluetooth names some of them in `CBATTError.Code`. Any other code is 
passed through as its number.

Codes `0x01`-`0x13` and `0xFD`-`0xFF` come from the peripheral and are defined by the Bluetooth Core
Specification (Vol 3, Part F, 3.4.1.1, and the Core Specification Supplement). `0x80`-`0x9F` are
left to the peripheral's firmware for its own errors.

| Code | `BBError` | `CBATTError.Code` | Meaning |
| --- | --- | --- | --- |
| `0x01` | `GATT_INVALID_HANDLE` | `invalidHandle` | The attribute handle isn't valid on this peripheral. |
| `0x02` | `GATT_READ_NOT_PERMIT` | `readNotPermitted` | The attribute can't be read. |
| `0x03` | `GATT_WRITE_NOT_PERMIT` | `writeNotPermitted` | The attribute can't be written. |
| `0x04` | `GATT_INVALID_PDU` | `invalidPdu` | The request was malformed. |
| `0x05` | `GATT_INSUF_AUTHENTICATION` | `insufficientAuthentication` | The attribute needs an authenticated (paired) link. |
| `0x06` | `GATT_REQ_NOT_SUPPORTED` | `requestNotSupported` | The peripheral doesn't support this request. |
| `0x07` | `GATT_INVALID_OFFSET` | `invalidOffset` | The offset is past the end of the attribute. |
| `0x08` | `GATT_INSUF_AUTHORIZATION` | `insufficientAuthorization` | The attribute needs authorization. |
| `0x09` | `GATT_PREPARE_Q_FULL` | `prepareQueueFull` | Too many prepared writes are queued. |
| `0x0A` | `GATT_NOT_FOUND` | `attributeNotFound` | No attribute was found in the requested range. |
| `0x0B` | `GATT_NOT_LONG` | `attributeNotLong` | The attribute can't be read or written in parts. |
| `0x0C` | `GATT_INSUF_KEY_SIZE` | `insufficientEncryptionKeySize` | The encryption key is too short. |
| `0x0D` | `GATT_INVALID_ATTR_LEN` | `invalidAttributeValueLength` | The value has the wrong length for this attribute. |
| `0x0E` | `GATT_ERR_UNLIKELY` | `unlikelyError` | The request failed for an unspecified reason. |
| `0x0F` | `GATT_INSUF_ENCRYPTION` | `insufficientEncryption` | The attribute needs an encrypted link. |
| `0x10` | `GATT_UNSUPPORT_GRP_TYPE` | `unsupportedGroupType` | The attribute type isn't a supported grouping type. |
| `0x11` | `GATT_INSUF_RESOURCE` | `insufficientResources` | The peripheral ran out of resources. |
| `0x12` | `GATT_DATABASE_OUT_OF_SYNC` | - | The client's copy of the attribute database is out of date. |
| `0x13` | `GATT_VALUE_NOT_ALLOWED` | - | The value isn't allowed for this attribute. |
| `0xFD` | `GATT_CCC_CFG_ERR` | - | A Client Characteristic Configuration descriptor is improperly configured. |
| `0xFE` | `GATT_PRC_IN_PROGRESS` | - | A procedure is already in progress. |
| `0xFF` | `GATT_OUT_OF_RANGE` | - | The value is out of range. |

## Background updates

iOS suspends your app shortly after it leaves the foreground. To keep receiving data in the background, 
add the `bluetooth-central` background mode to your app's `Info.plist`, or enable **Uses Bluetooth LE
accessories** under **Signing & Capabilities → Background Modes** in Xcode:

```xml
<key>UIBackgroundModes</key>
<array>
    <string>bluetooth-central</string>
</array>
```

With it, iOS notifies your app whenever a connected peripheral sends a notification, connects or
disconnects, so BlueBreeze's publishers and `async` operations keep working. 

Even so, there are limits:
- **Keep background work short.** Each wake-up only gives your app a few seconds of execution
  time before it's suspended again. For longer work, wrap it in
  `UIApplication.beginBackgroundTask(withName:expirationHandler:)`.
- **Scanning in the background needs service UUIDs.** Pass `serviceUuids` to `scanStart`: a scan
  with `nil` finds nothing while the app is in the background. iOS also skips duplicate advertisements 
  and scans less often, so expect fewer `scanResults` and slower discovery.
- **Reconnecting can time out.** `connect()` times out after 5 seconds like every other
  operation (throwing a `BBError` with reason `.timeout`, see [Errors](#errors)), so it can't wait
  indefinitely for a device to come back in range. Watch `connectionStatus` and retry `connect()`
  when you expect the device to be reachable again.
- **No relaunch after termination.** BlueBreeze doesn't support CoreBluetooth state preservation
  and restoration. If iOS terminates your app in the background (e.g. under memory pressure),
  connections are dropped and the app isn't relaunched for Bluetooth events. Apps the user
  force-quits from the app switcher are never relaunched for Bluetooth, with or without
  restoration.

## Documentation

The public API is fully documented with DocC. Generate and view it locally with:

```bash
swift package generate-documentation --target BlueBreeze
swift package --disable-sandbox preview-documentation --target BlueBreeze
```

Or browse it in Xcode via **Product > Build Documentation**.

## License

BlueBreeze is available under the MIT license. See [LICENSE](LICENSE) for details.
