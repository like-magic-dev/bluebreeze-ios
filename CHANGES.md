# Unreleased

- Timed-out operations now throw `BBError.timedOut(after:)`, with reason `.timeout`, instead of
  `BBError.operationCancelled`.
- Every error thrown by BlueBreeze's async APIs is now a `BBError` with a machine-readable `reason`
  (`BBError.Reason`), so callers can branch on it instead of on `message`:
  - `.timeout(TimeInterval)`: the peripheral didn't complete the operation within its time limit.
  - `.cancelled`: `BBDevice.disconnect()` was called while the operation was queued or running.
  - `.disconnected`: the peripheral disconnected while the operation was queued or running.
  - `.deviceUnavailable`: the owning `BBDevice` is no longer available.
  - `.bleUnavailable(BBState)`: Bluetooth is not powered on.
  - `.connectFailed`: CoreBluetooth reported that the connection attempt failed.
  - `.gatt(Int)`: the peripheral answered with an ATT error, carrying its status code.
  - `.unknown`: anything else, described by `message`.
- Losing the link to a peripheral now fails its running and queued operations with a
  `.disconnected` error instead of `BBError.operationCancelled` (or the raw CoreBluetooth error);
  only `disconnect()` still cancels operations with `.cancelled`. Bluetooth powering off fails them
  with `.bleUnavailable`.
- Errors reported by CoreBluetooth are now wrapped in a `BBError` instead of being rethrown as
  they are: a `CBATTError` becomes `.gatt` with its code, `CBError.peripheralDisconnected` and
  `CBError.connectionTimeout` become `.disconnected`, and anything else becomes `.unknown` with the
  system's description as `message`.
- Renamed `BBError.notPoweredOn(_:)` to `BBError.bleUnavailable(_:)`. The old name is deprecated.
- Added `BBError.disconnected` and `BBError.gatt(_:message:)`.
- Added constants on `BBError` for the known GATT status codes carried by `.gatt`, e.g.
  `BBError.GATT_INSUF_AUTHENTICATION`.
- **Breaking:** `BBError`'s initializers are no longer public: `BBError.init(message:)` is removed.
  Build errors with the static factories instead, e.g. `BBError.unknown`.
- `BBState` is now `Sendable`.

# 1.1.1

- Add localised error to `BBError`

# 1.1.0

**Breaking changes**
- Every observable property is now a `BBObservable` instead of a `CurrentValueSubject`:
  - `value` returns the current value, as before.
  - `values` emits the current value and then new values. Use it if you need replay of the current
    value on subscription.
  - `updates` emits only new values. Use it if you only want to subscribe to future updates.
- Removed `BBCharacteristic.notifications`, use `data.updates` instead.
- Removed the `CurrentValueSubject.updates` extension.

# 1.0.2

- Add `notifications` property to `BBCharacteristic` as a pure data stream without replay.

# 1.0.1

Bug fixes and robustness changes to the operation queue:
- `disconnect()` cancels whatever operation is executing or queued.
- Fixed read/subscribe stale data on failure, now surfacing the error.

# 1.0.0

BlueBreeze's first stable release. This version focuses on correctness of the operation queue,
full public API documentation, and a fully unit-tested, mockable CoreBluetooth layer — no
breaking changes to the public API since the beta 0.0.x releases.
