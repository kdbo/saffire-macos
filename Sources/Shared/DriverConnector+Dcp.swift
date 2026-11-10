// DICE III control-protocol (DCP) commands through the driver: selector 1018
// submits one command, 1019 returns its result. The driver owns the device's
// DCP mailbox (owner, reset, sequence numbers); this is a plain request/reply.
import Foundation
import IOKit

extension ASFWDriverConnector {
    /// Sends one DCP command and returns the device's reply payload, padded to
    /// whole quadlets. `payload` is in wire order (see SaffireDcp.wire);
    /// `length` is its meaningful size when it is padded.
    func dcpCommand(_ device: FWDeviceInfo, category: UInt16, command: UInt16,
                    payload: Data = Data(), length: Int? = nil, timeout: TimeInterval = 4) throws -> Data {
        guard isConnected else { throw SaffireMixerError.unavailable("The driver is not connected.") }
        var request = Data()
        withUnsafeBytes(of: device.guid.littleEndian) { request.append(contentsOf: $0) }
        withUnsafeBytes(of: category.littleEndian) { request.append(contentsOf: $0) }
        withUnsafeBytes(of: command.littleEndian) { request.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(length ?? payload.count).littleEndian) { request.append(contentsOf: $0) }
        request += payload

        var requestID: UInt64 = 0
        var requestIDCount: UInt32 = 1
        let submitted = request.withUnsafeBytes { input in
            IOConnectCallMethod(connection, Method.submitDcpCommand.rawValue, nil, 0,
                                input.baseAddress, request.count, &requestID, &requestIDCount, nil, nil)
        }
        guard submitted == KERN_SUCCESS else {
            throw SaffireMixerError.unavailable("The TCD3070 control channel is unavailable (\(interpretIOReturn(submitted))).")
        }

        // A reply takes a few milliseconds and live faders send one command
        // per frame, so poll finely: each call is a cheap user-client lookup.
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            var scalarsIn: [UInt64] = [requestID]
            var scalarsOut: [UInt64] = [0, 0]
            var scalarOutputCount: UInt32 = 2
            var reply = Data(count: 1024)
            var replySize = reply.count
            let kr = reply.withUnsafeMutableBytes { output in
                scalarsIn.withUnsafeMutableBufferPointer { inPtr in
                    scalarsOut.withUnsafeMutableBufferPointer { outPtr in
                        IOConnectCallMethod(connection, Method.getDcpCommandResult.rawValue,
                                            inPtr.baseAddress, 1, nil, 0,
                                            outPtr.baseAddress, &scalarOutputCount, output.baseAddress, &replySize)
                    }
                }
            }
            if kr == kIOReturnNotReady {
                Thread.sleep(forTimeInterval: 0.0002)
                continue
            }
            guard kr == KERN_SUCCESS else {
                throw SaffireMixerError.unavailable("TCD3070 command failed (\(interpretIOReturn(kr))).")
            }
            let status = kern_return_t(bitPattern: UInt32(truncatingIfNeeded: scalarsOut[0]))
            guard status == KERN_SUCCESS else {
                let detail = status == kIOReturnError
                    ? String(format: "device status %u", UInt32(truncatingIfNeeded: scalarsOut[1]))
                    : interpretIOReturn(status)
                throw SaffireMixerError.unavailable("TCD3070 command \(category)/\(command) failed (\(detail)).")
            }
            return reply.prefix(min(replySize, reply.count))
        } while Date() < deadline
        throw SaffireMixerError.unavailable("TCD3070 command \(category)/\(command) timed out.")
    }
}
