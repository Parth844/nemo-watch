// MacBluetooth.swift — reach Ollama on your Mac over Bluetooth LE when there's no shared Wi‑Fi.
// The Mac runs NemoBridge (MacBridge/ in this project), which advertises the service below.
// Protocol: first byte of every packet is a flag, the rest UTF-8.
//   watch → Mac: 0 = more, 1 = last chunk of a JSON request {"system","user","model"}.
//   Mac → watch: 0 = text piece, 1 = done, 2 = error message.
import Foundation
import CoreBluetooth

@MainActor
final class MacBluetooth: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = MacBluetooth()

    nonisolated(unsafe) private static let service = CBUUID(string: "6E656D6F-0001-4D61-6342-726964676501")
    nonisolated(unsafe) private static let requestID = CBUUID(string: "6E656D6F-0002-4D61-6342-726964676501")
    nonisolated(unsafe) private static let responseID = CBUUID(string: "6E656D6F-0003-4D61-6342-726964676501")

    enum BTError: LocalizedError {
        case off, denied, notFound, lost, mac(String)
        var errorDescription: String? {
            switch self {
            case .off: "Bluetooth is off on the watch."
            case .denied: "Nemo isn't allowed to use Bluetooth. Turn it on in Settings → Privacy & Security → Bluetooth."
            case .notFound: "Can't find your Mac over Wi‑Fi or Bluetooth. Is it awake, nearby, with NemoBridge running?"
            case .lost: "Lost the Bluetooth connection to your Mac."
            case .mac(let m): "Mac: \(m)"
            }
        }
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var request: CBCharacteristic?
    private var response: CBCharacteristic?
    private var ready = false
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var current: AsyncThrowingStream<String, Error>.Continuation?

    /// Connects (or reuses the connection) within about 10 seconds.
    func connect() async throws {
        if ready, peripheral?.state == .connected { return }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            waiters.append(c)
            if waiters.count > 1 { return } // already connecting
            if central == nil {
                central = CBCentralManager(delegate: self, queue: nil)
            } else {
                startScan()
            }
            Task {
                try? await Task.sleep(for: .seconds(10))
                if !waiters.isEmpty {
                    central?.stopScan()
                    if let p = peripheral, !ready { central?.cancelPeripheralConnection(p) }
                    finish(BTError.notFound)
                }
            }
        }
    }

    func stream(system: String, user: String, model: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try await connect()
                    guard let peripheral, let request else { throw BTError.lost }
                    current?.finish(throwing: CancellationError())
                    current = continuation
                    let body = try JSONSerialization.data(withJSONObject: ["system": system, "user": user, "model": model])
                    let size = max(20, peripheral.maximumWriteValueLength(for: .withResponse) - 1)
                    var offset = 0
                    while offset < body.count {
                        let end = min(offset + size, body.count)
                        let flag: UInt8 = end == body.count ? 1 : 0
                        peripheral.writeValue(Data([flag]) + body[offset..<end], for: request, type: .withResponse)
                        offset = end
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func startScan() {
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            // Already known from before? Reconnect directly.
            if let known = central.retrieveConnectedPeripherals(withServices: [Self.service]).first {
                attach(known)
            } else {
                central.scanForPeripherals(withServices: [Self.service])
            }
        case .poweredOff: finish(BTError.off)
        case .unauthorized: finish(BTError.denied)
        case .unsupported: finish(BTError.notFound)
        default: break // wait for the state update
        }
    }

    private func attach(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        central?.connect(p)
    }

    private func finish(_ error: Error?) {
        let list = waiters
        waiters = []
        for w in list {
            if let error { w.resume(throwing: error) } else { w.resume() }
        }
    }

    // MARK: Central

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated { if !waiters.isEmpty { startScan() } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            central.stopScan()
            attach(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([MacBluetooth.service])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { finish(BTError.notFound) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            ready = false
            request = nil
            response = nil
            finish(BTError.lost)
            current?.finish(throwing: BTError.lost)
            current = nil
        }
    }

    // MARK: Peripheral

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == MacBluetooth.service }) else {
            MainActor.assumeIsolated { finish(BTError.notFound) }
            return
        }
        peripheral.discoverCharacteristics([MacBluetooth.requestID, MacBluetooth.responseID], for: service)
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            request = service.characteristics?.first { $0.uuid == Self.requestID }
            response = service.characteristics?.first { $0.uuid == Self.responseID }
            guard let response, request != nil else { finish(BTError.notFound); return }
            peripheral.setNotifyValue(true, for: response)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error { finish(error); return }
            ready = true
            finish(nil)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value, let flag = value.first else { return }
        let text = String(decoding: value.dropFirst(), as: UTF8.self)
        MainActor.assumeIsolated {
            switch flag {
            case 0: current?.yield(text)
            case 1: current?.finish(); current = nil
            default: current?.finish(throwing: BTError.mac(text)); current = nil
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated { current?.finish(throwing: error); current = nil }
    }
}
