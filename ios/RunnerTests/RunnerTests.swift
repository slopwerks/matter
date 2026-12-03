import Flutter
import UIKit
import XCTest
@testable import Runner

private final class KeyboardTestMessenger: NSObject, FlutterBinaryMessenger {
  private(set) var handlers: [String: FlutterBinaryMessageHandler] = [:]

  func send(onChannel channel: String, message: Data?) {}
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    callback?(nil)
  }
  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    handlers[channel] = handler
    return 1
  }
  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) { handlers.removeAll() }
}

class RunnerTests: XCTestCase {

  func testKeyboardBridgeReleasesChannelsAndDoesNotRetainItself() {
    let messenger = KeyboardTestMessenger()
    let center = NotificationCenter()
    var bridge: KeyboardInsetsBridge? = KeyboardInsetsBridge(messenger: messenger, notifications: center) { nil }
    weak var retained = bridge
    XCTAssertNotNil(messenger.handlers["moe.aks.matter/keyboard_insets"])
    XCTAssertNotNil(messenger.handlers["moe.aks.matter/keyboard_state"])
    var events = 0
    _ = bridge?.onListen(withArguments: nil) { _ in events += 1 }
    bridge?.dispose()
    bridge?.dispose()
    XCTAssertTrue(messenger.handlers.isEmpty)
    center.post(name: UIResponder.keyboardWillShowNotification, object: nil)
    XCTAssertEqual(events, 1, "Only the initial non-animating snapshot is delivered")
    bridge = nil
    XCTAssertNil(retained)

    bridge = KeyboardInsetsBridge(messenger: messenger, notifications: center) { nil }
    weak var withoutDispose = bridge
    bridge = nil
    XCTAssertNil(withoutDispose, "Stream handler must not keep the bridge alive")
    XCTAssertTrue(messenger.handlers.isEmpty)
  }

  func testKeyboardInsetMatchesDockedFloatingAndSlideOverGeometry() {
    let screen = CGRect(x: 0, y: 0, width: 400, height: 800)
    XCTAssertEqual(KeyboardInsetsBridge.inset(
      frame: CGRect(x: 0, y: 620, width: 400, height: 180),
      view: screen, screen: screen, scale: 3
    ), 540)
    XCTAssertEqual(KeyboardInsetsBridge.inset(
      frame: CGRect(x: 100, y: 400, width: 200, height: 180),
      view: screen, screen: screen, scale: 3
    ), 0)
    XCTAssertEqual(KeyboardInsetsBridge.inset(
      frame: CGRect(x: 0, y: 520, width: 400, height: 180),
      view: CGRect(x: 0, y: 0, width: 400, height: 700),
      screen: screen, scale: 2, slideOver: true
    ), 360)
  }

  func testKeyboardCompletionWhileViewDetachedClearsAnimatingWithoutInventingHeight() {
    let messenger = KeyboardTestMessenger()
    let center = NotificationCenter()
    let controller = UIViewController()
    let window = UIWindow(frame: UIScreen.main.bounds)
    window.rootViewController = controller
    window.isHidden = false
    controller.loadViewIfNeeded()
    window.layoutIfNeeded()
    let bridge = KeyboardInsetsBridge(messenger: messenger, notifications: center) { controller }
    defer { bridge.dispose(); window.isHidden = true }
    var events: [[String: Any]] = []
    _ = bridge.onListen(withArguments: nil) { events.append($0 as! [String: Any]) }
    let frame = CGRect(x: 0, y: window.screen.bounds.maxY - 180,
                       width: window.screen.bounds.width, height: 180)
    let info: [AnyHashable: Any] = [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame)]
    center.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: info)
    XCTAssertEqual(events.last?["animating"] as? Bool, true)
    window.rootViewController = nil
    controller.view.removeFromSuperview()
    XCTAssertNil(controller.view.window)
    center.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil, userInfo: info)
    XCTAssertEqual(events.last?["animating"] as? Bool, false)
    XCTAssertNil(events.last?["height"], "An unavailable window must not confirm a zero inset")
    _ = bridge.onCancel(withArguments: nil)
    let countBeforeReplay = events.count
    _ = bridge.onListen(withArguments: nil) { events.append($0 as! [String: Any]) }
    XCTAssertEqual(events.count, countBeforeReplay + 1)
    XCTAssertEqual(events.last?["animating"] as? Bool, false)
    XCTAssertNil(events.last?["height"])
    window.rootViewController = controller
    window.layoutIfNeeded()
    center.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil, userInfo: info)
    XCTAssertEqual(events.last?["height"] as? CGFloat, 180 * window.screen.scale)
  }

  func testKeyboardNotificationsPublishFinalHeightAndHideToExistingListener() {
    let messenger = KeyboardTestMessenger()
    let center = NotificationCenter()
    let controller = UIViewController()
    let window = UIWindow(frame: UIScreen.main.bounds)
    window.rootViewController = controller
    window.isHidden = false
    controller.loadViewIfNeeded()
    window.layoutIfNeeded()
    let bridge = KeyboardInsetsBridge(
      messenger: messenger, notifications: center
    ) { controller }
    var events: [[String: Any]] = []
    _ = bridge.onListen(withArguments: nil) { events.append($0 as! [String: Any]) }
    let frame = CGRect(x: 0, y: window.screen.bounds.maxY - 180,
                       width: window.screen.bounds.width, height: 180)
    let localInfo: [AnyHashable: Any] = [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame)]
    center.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: localInfo)
    XCTAssertEqual(events.last?["animating"] as? Bool, true)
    XCTAssertNil(events.last?["height"])
    center.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil, userInfo: localInfo)
    XCTAssertEqual(events.last?["animating"] as? Bool, false)
    XCTAssertEqual(events.last?["height"] as? CGFloat, 180 * window.screen.scale)
    let count = events.count
    let foreign: [AnyHashable: Any] = [
      UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame),
      UIResponder.keyboardIsLocalUserInfoKey: false,
    ]
    for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardDidChangeFrameNotification] {
      center.post(name: name, object: nil, userInfo: foreign)
      center.post(name: name, object: nil,
                  userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: .zero)])
    }
    XCTAssertEqual(events.count, count, "Rejected notifications must not overwrite completion state")
    center.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: foreign)
    center.post(name: UIResponder.keyboardDidHideNotification, object: nil)
    XCTAssertEqual(events.last?["height"] as? CGFloat, 0)
    _ = bridge.onCancel(withArguments: nil)
    bridge.dispose()
    window.isHidden = true
  }

}
