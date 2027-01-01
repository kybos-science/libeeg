// SPDX-License-Identifier: Apache-2.0
import CoreBluetooth
import Foundation
import CLibEEG

/// One owned data notification. Arrival time is host uptime, not sampling time.
public struct AthenaPacket: Sendable {
    public let epoch, ordinal, arrivalNS: UInt64
    public let source: UInt32
    public let data: Data

    /// The pointer and its bytes are valid only for the duration of body.
    public func withMessage<T>(_ body: (UnsafePointer<eeg_message>) throws -> T) rethrows -> T {
        try data.withUnsafeBytes { bytes in
            var msg = eeg_message(epoch: epoch, ordinal: ordinal, arrival_ns: arrivalNS,
                                  source: source, bytes: bytes.bindMemory(to: UInt8.self).baseAddress,
                                  len: bytes.count)
            return try withUnsafePointer(to: &msg, body)
        }
    }

    // Auxiliary traffic alone must not keep an interrupted EEG session alive.
    var hasSamples: Bool {
        var found = false
        withMessage { msg in
            _ = eeg_athena().pointee.decode(msg, { context, event in
                if let event, event.pointee.kind == UInt32(EEG_SAMPLES) {
                    context?.assumingMemoryBound(to: Bool.self).pointee = true
                }
            }, &found)
        }
        return found
    }
}

struct AthenaCommand {
    let data: Data
    let delayMS: UInt32

    static func read(_ index: UInt32) throws -> AthenaCommand? {
        var bytes = [UInt8](repeating: 0, count: 7)
        var delay: UInt32 = 0
        let n = eeg_athena_command(index, &bytes, bytes.count, &delay)
        guard n >= 0, n <= bytes.count else { throw AthenaBluetooth.Failure.driver }
        if n == 0 { return nil }
        return AthenaCommand(data: Data(bytes.prefix(Int(n))), delayMS: delay)
    }
}

/// Foreground Muse S Athena transport. Create, retain and use on the main actor.
@MainActor
public final class AthenaBluetooth: NSObject {
    public enum Failure: Error {
        case bluetoothUnavailable, noDevices, setupTimeout, missingProfile, driver
        case disconnected, noSamples, stalled
    }

    public var onDevice: ((UUID, String?) -> Void)?
    public var onPacket: ((AthenaPacket) -> Void)?
    public var onEnd: ((Error?) -> Void)?

    private enum Phase { case idle, waiting, scanning, choosing, connecting, subscribing, starting, streaming }
    private var phase = Phase.idle
    private var central: CBCentralManager?
    private var devices: [UUID: CBPeripheral] = [:]
    private var peer: CBPeripheral?
    private var control: CBCharacteristic?
    private var subscriptions = Set<CBUUID>()
    private var epoch: UInt64 = 0, ordinal: UInt64 = 0
    private var lastSample: UInt64?
    private var commandIndex: UInt32 = 0
    private var deadline: Task<Void, Never>?
    private var pacing: Task<Void, Never>?
    private static let service = CBUUID(string: "FE8D")
    private static let ids = [1, 19, 20].map {
        CBUUID(string: String(format: "273e%04x-4c4d-454d-96be-f03bac821358", $0))
    }

    /// Start a bounded scan. Choose a discovered UUID with connect(_:) or call stop().
    @discardableResult public func scan() -> Bool {
        guard phase == .idle else { return false }
        guard eeg_athena().pointee.abi_version == EEG_ABI_VERSION else {
            onEnd?(Failure.driver)
            return false
        }
        phase = .waiting
        central = CBCentralManager(delegate: self, queue: .main)
        after(seconds: 15) { $0.finish(Failure.bluetoothUnavailable) }
        return true
    }

    @discardableResult public func connect(_ id: UUID) -> Bool {
        guard phase == .scanning || phase == .choosing,
              let device = devices[id], let central else { return false }
        central.stopScan()
        phase = .connecting
        peer = device
        devices.removeAll()
        epoch += 1
        ordinal = 0
        commandIndex = 0
        device.delegate = self
        after(seconds: 20) { $0.finish(Failure.setupTimeout) }
        central.connect(device)
        return true
    }

    public func stop() { finish(nil) }

    private func finish(_ error: Error?) {
        guard phase != .idle else { return }
        phase = .idle
        deadline?.cancel()
        pacing?.cancel()
        pacing = nil
        central?.delegate = nil
        if central?.isScanning == true { central?.stopScan() }
        if let peer {
            peer.delegate = nil
            if peer.state == .connected, commandIndex > 0, let control, peer.canSendWriteWithoutResponse,
               let stop = try? AthenaCommand.read(255) {
                peer.writeValue(stop.data, for: control, type: .withoutResponse)
            }
            central?.cancelPeripheralConnection(peer)
        }
        peer = nil
        central = nil
        control = nil
        subscriptions.removeAll()
        devices.removeAll()
        onEnd?(error)
    }

    private func after(seconds: Double, _ action: @escaping @MainActor (AthenaBluetooth) -> Void) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if let self, !Task.isCancelled { action(self) }
        }
    }

    private func advance() {
        guard phase == .starting, pacing == nil, let peer, let control else { return }
        do {
            guard let command = try AthenaCommand.read(commandIndex) else {
                phase = .streaming
                after(seconds: 8) { $0.finish(Failure.noSamples) }
                return
            }
            guard peer.canSendWriteWithoutResponse else { return }
            peer.writeValue(command.data, for: control, type: .withoutResponse)
            commandIndex += 1
            pacing = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(command.delayMS) * 1_000_000)
                guard let self, !Task.isCancelled else { return }
                self.pacing = nil
                self.advance()
            }
        } catch { finish(error) }
    }

    private func checkStall() {
        guard let lastSample else { return }
        let elapsed = DispatchTime.now().uptimeNanoseconds - lastSample
        if elapsed >= 1_000_000_000 {
            finish(Failure.stalled)
        } else {
            after(seconds: Double(1_000_000_000 - elapsed) / 1e9) { $0.checkStall() }
        }
    }
}

extension AthenaBluetooth: @preconcurrency CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central else { return }
        if phase == .waiting && (manager.state == .unknown || manager.state == .resetting) { return }
        guard manager.state == .poweredOn else { return finish(Failure.bluetoothUnavailable) }
        guard phase == .waiting else { return }
        phase = .scanning
        manager.scanForPeripherals(withServices: [Self.service])
        after(seconds: 6) { host in
            host.central?.stopScan()
            host.phase = .choosing
            if host.devices.isEmpty { host.finish(Failure.noDevices) }
        }
    }

    public func centralManager(_ manager: CBCentralManager, didDiscover device: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard manager === central, phase == .scanning else { return }
        devices[device.identifier] = device
        onDevice?(device.identifier, advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? device.name)
    }

    public func centralManager(_ manager: CBCentralManager, didConnect device: CBPeripheral) {
        guard manager === central, device === peer, phase == .connecting else { return }
        device.discoverServices([Self.service])
    }

    public func centralManager(_ manager: CBCentralManager, didFailToConnect device: CBPeripheral,
                               error: Error?) {
        if manager === central && device === peer { finish(error ?? Failure.disconnected) }
    }

    public func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral device: CBPeripheral,
                               error: Error?) {
        if manager === central && device === peer { finish(error ?? Failure.disconnected) }
    }
}

extension AthenaBluetooth: @preconcurrency CBPeripheralDelegate {
    public func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === peer, phase == .connecting else { return }
        guard error == nil, let service = device.services?.first(where: { $0.uuid == Self.service })
            else { return finish(error ?? Failure.missingProfile) }
        device.discoverCharacteristics(Self.ids, for: service)
    }

    public func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                           error: Error?) {
        guard device === peer, phase == .connecting, service.uuid == Self.service else { return }
        let chars = service.characteristics?.filter { Self.ids.contains($0.uuid) } ?? []
        guard error == nil, Set(chars.map(\.uuid)).count == Self.ids.count,
              let cmd = chars.first(where: { $0.uuid == Self.ids[0] }),
              cmd.properties.contains(.writeWithoutResponse)
            else { return finish(error ?? Failure.missingProfile) }
        control = cmd
        phase = .subscribing
        for char in chars { device.setNotifyValue(true, for: char) }
    }

    public func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor char: CBCharacteristic,
                           error: Error?) {
        guard device === peer, Self.ids.contains(char.uuid) else { return }
        guard error == nil, char.isNotifying else { return finish(error ?? Failure.missingProfile) }
        subscriptions.insert(char.uuid)
        if phase == .subscribing && subscriptions.count == Self.ids.count {
            phase = .starting
            lastSample = nil
            advance()
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse device: CBPeripheral) {
        if device === peer { advance() }
    }

    public func peripheral(_ device: CBPeripheral, didUpdateValueFor char: CBCharacteristic,
                           error: Error?) {
        guard device === peer else { return }
        if let error { return finish(error) }
        guard phase == .streaming, let data = char.value,
              let slot = Self.ids.firstIndex(of: char.uuid), slot != 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let packet = AthenaPacket(epoch: epoch, ordinal: ordinal, arrivalNS: now,
                                  source: slot == 1 ? 19 : 20, data: data)
        ordinal += 1
        if packet.hasSamples {
            if let lastSample {
                if now - lastSample >= 1_000_000_000 { return finish(Failure.stalled) }
            } else {
                after(seconds: 1) { $0.checkStall() }
            }
            lastSample = now
        }
        onPacket?(packet)
    }
}
