import XCTest
@testable import Tooget

final class ToogetTests: XCTestCase {
    func testNeutralASCIILayoutDetection() {
        let controller = InputSourceController.shared
        XCTAssertTrue(controller.isNeutralASCIILayout("com.apple.keylayout.ABC"))
        XCTAssertTrue(controller.isNeutralASCIILayout("com.apple.keylayout.US"))
        XCTAssertFalse(controller.isNeutralASCIILayout("com.apple.inputmethod.Korean.2SetKorean"))
        XCTAssertFalse(controller.isNeutralASCIILayout("com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese"))
    }

    func testHotkeyEnums() {
        XCTAssertEqual(LocalTriggerHotkey.leftCmdSpace.rawValue, "left_cmd_space")
        XCTAssertEqual(RemoteSwitchSignal.ctrlOptSpace.rawValue, "ctrl_opt_space")
    }
}
