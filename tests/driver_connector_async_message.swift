import Foundation
import IOKit
import Darwin.Mach

private var dispatched:[UInt64]=[]
private let callback2:IOAsyncCallback2 = {_,result,first,second in
    assert(result==KERN_SUCCESS)
    dispatched=[UInt64(UInt(bitPattern:first)),UInt64(UInt(bitPattern:second))]
}
private let callbackMany:IOAsyncCallback = {_,result,args,count in
    assert(result==KERN_SUCCESS)
    dispatched=(0..<Int(count)).map {UInt64(UInt(bitPattern:args![$0]))}
}

@main struct AsyncMessageTests {
    static func message(_ words:[UInt64],result:IOReturn=KERN_SUCCESS,tailPadding:Int=0)->Data {
        var header=mach_msg_header_t()
        var notification=OSNotificationHeader64()
        notification.type=UInt32(kIOAsyncCompletionNotificationType)
        notification.reference.1 = words.count==2 ? unsafeBitCast(callback2,to:UInt64.self) : unsafeBitCast(callbackMany,to:UInt64.self)
        notification.size=UInt32(MemoryLayout<IOReturn>.size+words.count*8)
        header.msgh_id=Int32(kOSNotificationMessageID)
        header.msgh_size=UInt32(MemoryLayout.size(ofValue:header)+MemoryLayout.size(ofValue:notification))+notification.size+UInt32(tailPadding)
        var data=withUnsafeBytes(of:&header){Data($0)}
        data.append(withUnsafeBytes(of:&notification){Data($0)})
        var completion=result
        data.append(withUnsafeBytes(of:&completion){Data($0)})
        for var word in words {data.append(withUnsafeBytes(of:&word){Data($0)})}
        data.append(Data(repeating:0,count:tailPadding))
        return data
    }
    static func main() {
        for words:[UInt64] in [[1,4],[7,0x44494345,0x123456789abcdef,9,1<<21],[8,0x4354524c,1,2,3,4,5,6]] {
            for padding in [0,4] {
            var data=message(words,tailPadding:padding)
            assert(DriverConnectorAsyncMessage.decode(data)==words)
            // Check interoperability with Apple's own notification extractor,
            // rather than validating only a second copy of our decoder.
            data.withUnsafeMutableBytes { bytes in
                var type:UInt32=0,reference:UInt=0,size:vm_size_t=0
                var content:UnsafeMutableRawPointer?
                let result=OSGetNotificationFromMessage(bytes.baseAddress!.assumingMemoryBound(to:mach_msg_header_t.self),0,&type,&reference,&content,&size)
                assert(result==KERN_SUCCESS && type==kIOAsyncCompletionNotificationType)
                assert(size==4+words.count*8 && content != nil)
                for i in words.indices {assert(content!.loadUnaligned(fromByteOffset:4+i*8,as:UInt64.self)==words[i])}
                dispatched=[]
                IODispatchCalloutFromMessage(nil,bytes.baseAddress!.assumingMemoryBound(to:mach_msg_header_t.self),nil)
                assert(dispatched==words,"Apple's dispatcher must receive the same values")
            }
            // Receivers provide a larger buffer than the actual Mach message.
            data.append(Data(repeating:0xaa,count:128))
            assert(DriverConnectorAsyncMessage.decode(data)==words)
            }
        }
        assert(DriverConnectorAsyncMessage.decode(message([1,4],result:kIOReturnError))==nil)
        assert(DriverConnectorAsyncMessage.decode(Data())==nil)
        let valid=message([1,0x44494345,0x1234,9,1<<21])
        for length in 0..<valid.count {assert(DriverConnectorAsyncMessage.decode(Data(valid.prefix(length)))==nil)}
        assert(DriverConnectorAsyncMessage.decode(message(Array(repeating:1,count:17)))==nil)
        print("IOKit async messages passed: Apple extractor compatibility, status/DICE/CTRL envelopes, receive-buffer tails, failures and truncated messages.")
    }
}
