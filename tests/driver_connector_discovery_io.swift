// Real discovery parser and transport, with only the IOKit boundary replaced.
import Foundation
import IOKit
import Darwin

struct DiscoveryLogMessage { enum Level { case warning, error } }
final class ASFWDriverConnector {
    enum Method: UInt32 { case getDiscoveredDevices = 16 }
    var isConnected = true
    var messages: [String] = []
    var errors: [String] = []
    lazy var transport = DriverConnectorTransport(connectionProvider: { 1 },
        interpretIOReturn: { "status \($0)" }, errorHandler: { [weak self] in self?.errors.append($0) })
    func log(_ message: String, level: DiscoveryLogMessage.Level) { messages.append(message) }
    func callStruct(_ selector: Method, input: Data? = nil, initialCap: Int = 64 * 1024,
                    traceCalls: Bool = true) -> Data? {
        transport.callStruct(selector: selector.rawValue, input: input, initialCap: initialCap, traceCalls: traceCalls)
    }
}

private enum DiscoveryBoundary { static var failNext = false }
func IOConnectCallStructMethod(_ connection: mach_port_t, _ selector: UInt32,
                               _ input: UnsafeRawPointer?, _ inputCount: Int,
                               _ output: UnsafeMutableRawPointer?, _ outputCount: UnsafeMutablePointer<Int>?) -> kern_return_t {
    if DiscoveryBoundary.failNext {
        DiscoveryBoundary.failNext = false
        return kIOReturnNotReady
    }
    // Empty device list: count plus padding, exactly the production header.
    output?.storeBytes(of: UInt64(0), as: UInt64.self)
    outputCount?.pointee = 8
    return KERN_SUCCESS
}

@main struct DiscoveryIOChecks {
    static func capture(_ work: () -> Void) -> String {
        fflush(stdout)
        let saved = dup(STDOUT_FILENO)
        precondition(saved >= 0)
        let pipe = Pipe()
        precondition(dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO) >= 0)
        work()
        fflush(stdout)
        precondition(dup2(saved, STDOUT_FILENO) >= 0)
        close(saved)
        pipe.fileHandleForWriting.closeFile()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
    static func main() {
        let connector = ASFWDriverConnector()
        let quiet = capture {
            for _ in 0..<10 { assert(connector.getDiscoveredDevices(reportActivity: false)?.isEmpty == true) }
        }
        assert(quiet.isEmpty && connector.messages.isEmpty && connector.errors.isEmpty,
               "Quiet mixer generation checks must remain quiet through the actual transport")
        let manual = capture { assert(connector.getDiscoveredDevices()?.isEmpty == true) }
        assert(manual.contains("callStruct:") && manual.contains("callStruct success:"),
               "Manual diagnostics must retain their low-level transport trace")
        DiscoveryBoundary.failNext = true
        _ = capture { assert(connector.getDiscoveredDevices(reportActivity: false) == nil) }
        assert(!connector.errors.isEmpty && connector.messages.contains(where: { $0.contains("failed") }),
               "Quiet operation must still publish real transport and discovery errors")
        print("Discovery I/O: quiet flag reaches actual transport, manual trace and genuine errors preserved")
    }
}
