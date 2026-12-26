import Testing
@testable import tb900_probe

@Test func mouseLayout() throws {
    let bytes: [UInt8] = [1, 0x81, 0xf0, 0xff, 0xff, 0, 0x40, 0xff, 2]
    let report = try #require(bytes.withUnsafeBufferPointer { MouseReport($0, id: 1) })
    #expect(report.buttons == 0x1081)
    #expect(report.x == -1 && report.y == 16384)
    #expect(report.wheel == -1 && report.pan == 2)
    #expect(Array(bytes.dropFirst()).withUnsafeBufferPointer { MouseReport($0, id: 1) } == report)
    #expect(bytes.withUnsafeBufferPointer { MouseReport($0, id: 2) } == nil)
    #expect([UInt8](repeating: 0, count: 7).withUnsafeBufferPointer { MouseReport($0, id: 1) } == nil)
}
