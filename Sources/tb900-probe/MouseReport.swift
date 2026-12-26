/// 047d:823c, Generic Desktop / Mouse, report 1. Some HID paths strip the ID byte.
struct MouseReport: Equatable {
    let buttons, x, y, wheel, pan: Int

    init?(_ bytes: UnsafeBufferPointer<UInt8>, id: UInt32) {
        guard id == 1, bytes.count == 8 || (bytes.count == 9 && bytes[0] == 1) else { return nil }
        let start = bytes.count - 8
        func word(_ i: Int) -> Int {
            Int(Int16(bitPattern: UInt16(bytes[start+i]) | UInt16(bytes[start+i+1]) << 8))
        }
        buttons = word(0) & 0x1fff
        x = word(2)
        y = word(4)
        wheel = Int(Int8(bitPattern: bytes[start+6]))
        pan = Int(Int8(bitPattern: bytes[start+7]))
    }
}
