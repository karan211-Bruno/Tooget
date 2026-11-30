import XCTest
@testable import MacRemote

final class MacRemoteTests: XCTestCase {
    func testKoreanKeyEventPacketEncoding() throws {
        // 'ㅎ' on Mac 2-Set keyboard corresponds to physical ANSI 'G' key (CGKeyCode 5)
        let original = KeyEventPayload(
            keyCode: 5,
            isKeyDown: true,
            isAutoRepeat: false,
            rawFlags: 0,
            isIMEToggle: false
        )
        let framed = try PacketFramer.encodeJSON(type: .keyEvent, value: original)
        XCTAssertEqual(framed.first, PacketType.keyEvent.rawValue)

        let payloadData = framed.subdata(in: 5..<framed.count)
        let decoded = try JSONDecoder().decode(KeyEventPayload.self, from: payloadData)
        XCTAssertEqual(decoded.keyCode, 5)
        XCTAssertTrue(decoded.isKeyDown)
        XCTAssertFalse(decoded.isIMEToggle)
    }

    func testResolutionRequestEncoding() throws {
        let req = ResolutionRequestPayload(
            logicalWidth: 1512,
            logicalHeight: 982,
            scaleFactor: 2.0,
            refreshRate: 60,
            matchHostPhysicalResolution: true
        )
        let framed = try PacketFramer.encodeJSON(type: .resolutionRequest, value: req)
        XCTAssertEqual(framed.first, PacketType.resolutionRequest.rawValue)

        let payloadData = framed.subdata(in: 5..<framed.count)
        let decoded = try JSONDecoder().decode(ResolutionRequestPayload.self, from: payloadData)
        XCTAssertEqual(decoded.logicalWidth, 1512)
        XCTAssertEqual(decoded.logicalHeight, 982)
        XCTAssertEqual(decoded.scaleFactor, 2.0)
        XCTAssertTrue(decoded.matchHostPhysicalResolution)
    }
}
