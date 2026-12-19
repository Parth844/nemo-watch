// NemoBridge — lets Nemo on the Apple Watch reach Ollama on this Mac over Bluetooth when
// there's no shared Wi‑Fi. The Mac advertises a Bluetooth LE service; the watch writes a
// request, the Mac streams Ollama's answer back as notifications.
//
// Protocol (both directions: first byte is a flag, the rest is UTF-8):
//   watch → Mac (request characteristic, write):   0 = more to come, 1 = last chunk.
//     The joined chunks are JSON: {"system": "...", "user": "...", "model": "..."}.
//   Mac → watch (response characteristic, notify):  0 = text piece, 1 = done, 2 = error message.
import Foundation
import CoreBluetooth

let serviceUUID = CBUUID(string: "6E656D6F-0001-4D61-6342-726964676501")
let requestUUID = CBUUID(string: "6E656D6F-0002-4D61-6342-726964676501")
let responseUUID = CBUUID(string: "6E656D6F-0003-4D61-6342-726964676501")
let ollama = URL(string: "http://127.0.0.1:11434/api/chat")!

func log(_ s: String) { print("[\(Date())] \(s)"); fflush(stdout) }

final class Bridge: NSObject, CBPeripheralManagerDelegate {
    private var manager: CBPeripheralManager!
    private let request = CBMutableCharacteristic(type: requestUUID, properties: [.write],
                                                  value: nil, permissions: [.writeable])
    private let response = CBMutableCharacteristic(type: responseUUID, properties: [.notify],
                                                   value: nil, permissions: [.readable])
    private var inbox = Data()
    private var outbox: [Data] = []
    private var chunkSize = 180
    private var job: Task<Void, Never>?

    override init() {
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        log("Bluetooth state \(peripheral.state.rawValue)")
        guard peripheral.state == .poweredOn else { return }
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [request, response]
        peripheral.removeAllServices()
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { log("add service failed: \(error)"); return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
                                     CBAdvertisementDataLocalNameKey: "Nemo Mac"])
        log("advertising")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        chunkSize = max(20, central.maximumUpdateValueLength - 1)
        log("watch subscribed, chunk \(chunkSize)")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests {
            guard let value = r.value, let flag = value.first else { continue }
            inbox.append(value.dropFirst())
            if flag == 1 {
                let body = inbox
                inbox = Data()
                handle(body)
            }
        }
        if let first = requests.first { peripheral.respond(to: first, withResult: .success) }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { pump() }

    private func handle(_ body: Data) {
        job?.cancel()
        outbox.removeAll()
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
              let user = json["user"] else { send(2, "Bad request"); return }
        log("request: \(user.prefix(80))")
        let payload: [String: Any] = [
            "model": json["model"] ?? "qwen2.5-coder:7b", "stream": true,
            "options": ["temperature": 0.2],
            "messages": [["role": "system", "content": json["system"] ?? ""], ["role": "user", "content": user]],
        ]
        job = Task { @MainActor in
            var req = URLRequest(url: ollama, timeoutInterval: 120)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: req)
                var pending = ""
                var last = Date()
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                    if let err = obj["error"] as? String { send(2, err); return }
                    if let msg = obj["message"] as? [String: Any], let piece = msg["content"] as? String {
                        pending += piece
                    }
                    // Batch tiny tokens into fewer Bluetooth packets.
                    if pending.utf8.count >= chunkSize || Date().timeIntervalSince(last) > 0.25 {
                        if !pending.isEmpty { send(0, pending); pending = "" }
                        last = Date()
                    }
                    if obj["done"] as? Bool == true { break }
                }
                if !pending.isEmpty { send(0, pending) }
                send(1, "")
                log("done")
            } catch {
                send(2, "Ollama on the Mac isn't answering: \(error.localizedDescription)")
            }
        }
    }

    /// Splits on character boundaries so every packet is valid UTF-8.
    /// Text goes out in as many packets as needed; "done" is one empty packet; an error is one
    /// packet, cut to fit.
    private func send(_ flag: UInt8, _ text: String) {
        if flag == 0 {
            var piece = ""
            for ch in text {
                if piece.utf8.count + String(ch).utf8.count > chunkSize {
                    outbox.append(Data([0]) + Data(piece.utf8)); piece = ""
                }
                piece.append(ch)
            }
            if !piece.isEmpty { outbox.append(Data([0]) + Data(piece.utf8)) }
        } else {
            var short = ""
            for ch in text where short.utf8.count + String(ch).utf8.count <= chunkSize { short.append(ch) }
            outbox.append(Data([flag]) + Data(short.utf8))
        }
        pump()
    }

    private func pump() {
        while let next = outbox.first {
            guard manager.updateValue(next, for: response, onSubscribedCentrals: nil) else { return }
            outbox.removeFirst()
        }
    }
}

let bridge = Bridge()
log("NemoBridge started")
dispatchMain()
