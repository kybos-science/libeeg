import CLibEEG
import Foundation

@main
struct TestHost {
    @MainActor static func main() throws {
        let host = AthenaBluetooth()
        precondition(!host.connect(UUID()))
        host.stop() // No scan, manager, permission prompt or Bluetooth activity.

        var commands: [AthenaCommand] = []
        while let command = try AthenaCommand.read(UInt32(commands.count)) {
            commands.append(command)
        }
        precondition(commands.count == 9)
        precondition(commands[3].data == Data([6] + Array("p1041\n".utf8)))
        precondition(commands[3].delayMS == 200)
        let stop = try AthenaCommand.read(255)
        precondition(stop?.data == Data([2, 104, 10]))

        var data = Data(repeating: 0, count: 42)
        data[0] = 42
        data[9] = 0x12
        let packet = AthenaPacket(epoch: 2, ordinal: 3, arrivalNS: 99, source: 20, data: data)
        data[9] = 0xff
        precondition(packet.hasSamples)
        packet.withMessage {
            let msg = $0.pointee
            precondition(msg.epoch == 2 && msg.ordinal == 3 && msg.arrival_ns == 99)
            precondition(msg.source == 20 && msg.len == 42 && msg.bytes[9] == 0x12)
        }
        precondition(!AthenaPacket(epoch: 2, ordinal: 4, arrivalNS: 100, source: 19, data: data).hasSamples)
        print("Apple transport command and notification checks passed")
    }
}
