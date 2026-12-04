import Flutter
import UIKit
import GameController

/// The channel retains this proxy, not the bridge that owns the channel.
private final class WeakKeyboardInsetsHandler: NSObject, FlutterStreamHandler {
  weak var bridge: KeyboardInsetsBridge?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    bridge?.onListen(withArguments: arguments, eventSink: events)
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    bridge?.onCancel(withArguments: arguments)
  }
}

/// UIKit completion, rather than a guessed pause in intermediate inset updates.
final class KeyboardInsetsBridge: NSObject, FlutterStreamHandler {
  private let channel: FlutterEventChannel
  private let stateChannel: FlutterMethodChannel
  private let viewController: () -> UIViewController?
  private let notifications: NotificationCenter
  private var observers: [NSObjectProtocol] = []
  private var sink: FlutterEventSink?
  private var animating = false
  private var lastHeight: CGFloat?

  init(
    messenger: FlutterBinaryMessenger,
    notifications: NotificationCenter = .default,
    viewController: @escaping () -> UIViewController?
  ) {
    channel = FlutterEventChannel(name: "moe.aks.matter/keyboard_insets", binaryMessenger: messenger)
    stateChannel = FlutterMethodChannel(name: "moe.aks.matter/keyboard_state", binaryMessenger: messenger)
    self.viewController = viewController
    self.notifications = notifications
    super.init()
    let handler = WeakKeyboardInsetsHandler()
    handler.bridge = self
    channel.setStreamHandler(handler)
    stateChannel.setMethodCallHandler { call, result in
      guard call.method == "hasHardwareKeyboard" else {
        result(FlutterMethodNotImplemented)
        return
      }
      if #available(iOS 14.0, *) {
        result(GCKeyboard.coalesced != nil)
      } else {
        result(false)
      }
    }
    for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillShowNotification,
                 UIResponder.keyboardWillHideNotification] {
      observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        guard Self.accepts(notification) else { return }
        self?.animating = true
        self?.lastHeight = nil
        self?.sink?(["animating": true])
      })
    }
    for name in [UIResponder.keyboardDidChangeFrameNotification, UIResponder.keyboardDidShowNotification,
                 UIResponder.keyboardDidHideNotification] {
      observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        self?.settled(notification)
      })
    }
  }

  private func settled(_ notification: Notification) {
    guard Self.accepts(notification) else { return }
    let hidden = notification.name == UIResponder.keyboardDidHideNotification
    guard hidden || notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] is NSValue else { return }
    animating = false
    lastHeight = nil
    guard let view = viewController()?.viewIfLoaded, let window = view.window else {
      // Completion is known, but detached geometry is not a zero-height inset.
      sink?(["animating": false])
      return
    }
    let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
    let screen = window.screen
    let viewFrame = view.convert(view.bounds, to: screen.coordinateSpace)
    let slideOver = view.traitCollection.userInterfaceIdiom == .pad
      && view.traitCollection.horizontalSizeClass == .compact
      && view.traitCollection.verticalSizeClass == .regular
    let height = hidden ? 0 : Self.inset(
      frame: frame, view: viewFrame, screen: screen.bounds, scale: screen.scale,
      slideOver: slideOver
    )
    lastHeight = height
    sink?(["animating": false, "height": height])
  }

  // Use Flutter's notification exclusions, including hide events from other apps.
  static func accepts(_ notification: Notification) -> Bool {
    if notification.name == UIResponder.keyboardWillHideNotification
      || notification.name == UIResponder.keyboardDidHideNotification { return true }
    let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
    if (notification.name == UIResponder.keyboardWillChangeFrameNotification
        || notification.name == UIResponder.keyboardDidChangeFrameNotification) && frame == .zero {
      return false
    }
    if frame.isEmpty { return true }
    return notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false
  }

  // Match Flutter's docked-keyboard inset: floating keyboards do not resize it.
  static func inset(
    frame: CGRect, view: CGRect, screen: CGRect, scale: CGFloat, slideOver: Bool = false
  ) -> CGFloat {
    guard !frame.isEmpty else { return 0 }
    var adjusted = frame
    if slideOver && frame.maxY != screen.maxY {
      adjusted.origin.y += max(0, screen.maxY - view.maxY)
    }
    guard round(adjusted.maxY) >= round(screen.maxY) else { return 0 }
    return max(0, frame.intersection(view).height) * scale
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    if animating {
      events(["animating": true])
    } else {
      var event: [String: Any] = ["animating": false]
      if let height = lastHeight { event["height"] = height }
      events(event)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  func dispose() {
    channel.setStreamHandler(nil)
    stateChannel.setMethodCallHandler(nil)
    sink = nil
    for observer in observers { notifications.removeObserver(observer) }
    observers.removeAll()
  }

  deinit { dispose() }
}
