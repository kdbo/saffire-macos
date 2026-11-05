import Foundation
import IOKit
import Darwin.Mach

// Decode IOKit's OSNotificationHeader64 + packed IOAsyncCompletionContent,
// including the alignment adjustment used by IODispatchCalloutFromMessage.
// The Mach message does not contain an independent scalar-count field.
enum DriverConnectorAsyncMessage {
    static func decode(_ data:Data)->[UInt64]? {
        data.withUnsafeBytes { bytes in
            let headerSize=MemoryLayout<mach_msg_header_t>.size
            guard bytes.count>=headerSize else {return nil}
            let header=bytes.loadUnaligned(as:mach_msg_header_t.self)
            let size=Int(header.msgh_size)
            guard header.msgh_id==kOSNotificationMessageID,size<=bytes.count,size>=headerSize else {return nil}
            var offset=headerSize
            if header.msgh_bits & UInt32(MACH_MSGH_BITS_COMPLEX) != 0 {
                let bodySize=MemoryLayout<mach_msg_body_t>.size
                let descriptorSize=MemoryLayout<mach_msg_port_descriptor_t>.size
                guard size-offset>=bodySize else {return nil}
                let body=bytes.loadUnaligned(fromByteOffset:offset,as:mach_msg_body_t.self)
                offset += bodySize
                guard Int(body.msgh_descriptor_count)<=(size-offset)/descriptorSize else {return nil}
                offset += Int(body.msgh_descriptor_count)*descriptorSize
            }
            let notificationSize=MemoryLayout<OSNotificationHeader64>.size
            guard size-offset>=notificationSize else {return nil}
            let notification=bytes.loadUnaligned(fromByteOffset:offset,as:OSNotificationHeader64.self)
            guard notification.type & UInt32(kIOKitNoticationTypeMask)==UInt32(kIOAsyncCompletionNotificationType) else {return nil}
            offset += notificationSize
            let padding=Int((notification.type>>UInt32(kIOKitNoticationTypeSizeAdjShift)) & UInt32(kIOKitNoticationMsgSizeMask))
            let resultSize=MemoryLayout<IOReturn>.size
            let available=size-offset-padding
            // The kernel's ReplyMsg64 has trailing structure alignment bytes;
            // notifyHeader.size names the content, excluding that tail padding.
            let contentSize=Int(notification.size)
            guard contentSize>=resultSize,contentSize<=available,available-contentSize<8,(contentSize-resultSize).isMultiple(of:MemoryLayout<UInt64>.size),
                  bytes.loadUnaligned(fromByteOffset:offset,as:IOReturn.self)==KERN_SUCCESS else {return nil}
            let count=(contentSize-resultSize)/MemoryLayout<UInt64>.size
            guard (2...Int(kMaxAsyncArgs)).contains(count) else {return nil}
            offset += resultSize
            return (0..<count).map {bytes.loadUnaligned(fromByteOffset:offset+$0*8,as:UInt64.self)}
        }
    }
}
