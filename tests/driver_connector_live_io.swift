// Compile the real LegacyIO extension against a memory-only IOKit boundary.
import Foundation
import IOKit

struct LogMessage { enum Level { case info, success, warning, error } }
final class ASFWDriverConnector {
    enum Method: UInt32 {
        case asyncRead = 8, asyncWrite = 9, getTransactionResult = 12
        case asyncBlockRead = 100, asyncBlockWrite, asyncCompareSwap
    }
    var isConnected = true
    var connection: io_connect_t = 0
    var errorPublications = 0
    var lastError: String? { didSet { errorPublications += 1 } }
    var messages: [String] = []
    func log(_ message: String, level: LogMessage.Level) { messages.append(message) }
    func interpretIOReturn(_ status: kern_return_t) -> String { "status \(status)" }
}

private enum IOKitFixture {
    static var statuses: [kern_return_t] = []
    static func call(_ selector: UInt32, output: UnsafeMutablePointer<UInt64>?,
                     count: UnsafeMutablePointer<UInt32>?, size: UnsafeMutablePointer<Int>?) -> kern_return_t {
        let status = statuses.isEmpty ? KERN_SUCCESS : statuses.removeFirst()
        if status == KERN_SUCCESS {
            if selector == ASFWDriverConnector.Method.getTransactionResult.rawValue {
                output?[0] = 0; output?[1] = 0; output?[2] = 0
                count?.pointee = 3
                size?.pointee = 0
            } else { output?.pointee = 1 }
        }
        return status
    }
}

// Local definitions shadow the imported C calls. No live connection is opened.
func IOConnectCallMethod(_ connection: mach_port_t, _ selector: UInt32,
                         _ input: UnsafePointer<UInt64>?, _ inputCount: UInt32,
                         _ inputStruct: UnsafeRawPointer?, _ inputStructSize: Int,
                         _ output: UnsafeMutablePointer<UInt64>?, _ outputCount: UnsafeMutablePointer<UInt32>?,
                         _ outputStruct: UnsafeMutableRawPointer?, _ outputStructSize: UnsafeMutablePointer<Int>?) -> kern_return_t {
    IOKitFixture.call(selector, output: output, count: outputCount, size: outputStructSize)
}
func IOConnectCallScalarMethod(_ connection: mach_port_t, _ selector: UInt32,
                               _ input: UnsafePointer<UInt64>?, _ inputCount: UInt32,
                               _ output: UnsafeMutablePointer<UInt64>?, _ outputCount: UnsafeMutablePointer<UInt32>?) -> kern_return_t {
    IOKitFixture.call(selector, output: output, count: outputCount, size: nil)
}

@main struct LiveIOChecks {
    static func main() {
        let connector = ASFWDriverConnector()
        connector.lastError = "earlier genuine failure"
        connector.errorPublications = 0
        IOKitFixture.statuses = Array(repeating: kIOReturnNotFound, count: 200)
        for _ in 0..<200 { assert(connector.getTransactionResult(handle: 1) == nil) }
        assert(connector.messages.isEmpty && connector.errorPublications == 0,
               "Normal pending polls must not log or invalidate the UI")
        assert(connector.lastError == "earlier genuine failure", "Pending must not erase an earlier real failure")
        assert(connector.getTransactionResult(handle: 1)?.status == 0)
        IOKitFixture.statuses = [kIOReturnNotReady]
        assert(connector.getTransactionResult(handle: 1) == nil)
        assert(connector.messages.count == 1 && connector.errorPublications == 1,
               "A real unready storage/driver must still report an error")

        connector.messages = []
        let data = Data([0, 0, 0, 1])
        assert(connector.asyncRead(destinationID: 1, addressHigh: 0, addressLow: 0, length: 4, reportActivity: false) == 1)
        assert(connector.asyncWrite(destinationID: 1, addressHigh: 0, addressLow: 0, payload: data, reportActivity: false) == 1)
        assert(connector.asyncBlockWrite(destinationID: 1, addressHigh: 0, addressLow: 0, payload: data, reportActivity: false) == 1)
        assert(connector.messages.isEmpty, "Successful live control traffic must not publish log arrays")
        assert(connector.asyncRead(destinationID: 1, addressHigh: 0, addressLow: 0, length: 4) == 1)
        assert(connector.messages.count == 1, "Manual diagnostic commands keep their activity log")
        IOKitFixture.statuses = [kIOReturnNotPermitted]
        assert(connector.asyncBlockWrite(destinationID: 1, addressHigh: 0, addressLow: 0, payload: data, reportActivity: false) == nil)
        assert(connector.messages.count == 2, "Quiet operation must never hide a failed write")
        print("Live I/O: pending polls stay silent, real failures remain visible and diagnostic logs stay available")
    }
}
