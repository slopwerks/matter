import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var pendingFileSaveResult: FlutterResult?
  private var openFileController: UIDocumentInteractionController?
  private var audioPlaybackBridge: AudioPlaybackBridge?
  private var keyboardInsetsBridge: KeyboardInsetsBridge?

  override func applicationWillTerminate(_ application: UIApplication) {
    keyboardInsetsBridge?.dispose()
    keyboardInsetsBridge = nil
    super.applicationWillTerminate(application)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MatterKeyboardInsets") {
      keyboardInsetsBridge = KeyboardInsetsBridge(messenger: registrar.messenger()) { [weak registrar] in
        registrar?.viewController
      }
    }
    audioPlaybackBridge = AudioPlaybackBridge(messenger: engineBridge.applicationRegistrar.messenger())
    let clipboard = FlutterMethodChannel(
      name: "moe.aks.matter/clipboard",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    clipboard.setMethodCallHandler { call, result in
      guard call.method == "readFiles" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let pasteboard = UIPasteboard.general
      let hasURLs = pasteboard.hasURLs
      let hasImages = pasteboard.hasImages
      guard hasURLs || hasImages else {
        result([])
        return
      }
      // Rich text often carries preview images alongside its plain-text
      // representation. Let Flutter paste the text instead of attaching a
      // preview or an unrelated binary representation.
      if !hasURLs && pasteboard.hasStrings {
        result([])
        return
      }
      let providers = pasteboard.itemProviders
      let preferText = pasteboard.hasStrings
      Self.clipboardQueue.async {
        do {
          let files = try Self.readClipboardFiles(
            providers: providers,
            preferText: preferText
          )
          DispatchQueue.main.async { result(files) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "clipboard_read_failed", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
    let channel = FlutterMethodChannel(
      name: "moe.aks.matter/file_saver",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(code: "unavailable", message: "无法打开文件", details: nil))
        return
      }
      switch call.method {
      case "saveFile": self.saveFile(arguments: call.arguments, result: result)
      case "openFile": self.openFile(arguments: call.arguments, result: result)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private static let clipboardMaxBytes = 64 * 1024 * 1024
  private static let clipboardQueue = DispatchQueue(
    label: "moe.aks.matter.clipboard",
    qos: .userInitiated
  )
  private static let clipboardTypeOrder = [
    UTType.png.identifier,
    UTType.jpeg.identifier,
    UTType.heic.identifier,
    UTType.gif.identifier,
    UTType.tiff.identifier,
    UTType.image.identifier,
    UTType.mpeg4Movie.identifier,
    UTType.quickTimeMovie.identifier,
    UTType.movie.identifier,
    UTType.mp3.identifier,
    UTType.mpeg4Audio.identifier,
    UTType.audio.identifier,
    UTType.pdf.identifier,
  ]

  private final class ClipboardLoadState {
    var item: NSSecureCoding?
    var error: Error?
  }

  private static func readClipboardFiles(
    providers: [NSItemProvider],
    preferText: Bool
  ) throws -> [[String: Any]] {
    var files: [[String: Any]] = []
    var total = 0
    for provider in providers {
      let remaining = clipboardMaxBytes - total
      guard remaining > 0 else { throw clipboardError(2) }
      if let url = try loadFileURL(from: provider) {
        let data = try readData(from: url, limit: remaining)
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        files.append([
          "name": url.lastPathComponent,
          "mime": type?.preferredMIMEType ?? "application/octet-stream",
          "bytes": FlutterStandardTypedData(bytes: data),
        ])
        total += data.count
        continue
      }
      guard !preferText else { continue }
      guard let payload = try loadPayload(from: provider, limit: remaining) else {
        continue
      }
      files.append([
        "name": payload.name,
        "mime": payload.type.preferredMIMEType ?? "application/octet-stream",
        "bytes": FlutterStandardTypedData(bytes: payload.data),
      ])
      total += payload.data.count
    }
    return files
  }

  private static func loadFileURL(from provider: NSItemProvider) throws -> URL? {
    guard let identifier = provider.registeredTypeIdentifiers.first(where: {
      UTType($0)?.conforms(to: .fileURL) == true
    }) else {
      return nil
    }
    guard let item = try loadItem(from: provider, typeIdentifier: identifier) else {
      return nil
    }
    let url: URL?
    if let value = item as? URL {
      url = value
    } else if let value = item as? NSURL {
      url = value as URL
    } else if let value = item as? Data {
      url = URL(dataRepresentation: value, relativeTo: nil)
    } else if let value = item as? String {
      url = URL(string: value)
    } else {
      url = nil
    }
    guard let url, url.isFileURL else { return nil }
    return url
  }

  private static func loadPayload(
    from provider: NSItemProvider,
    limit: Int
  ) throws -> (data: Data, type: UTType, name: String)? {
    var selected: (identifier: String, type: UTType, rank: Int, order: Int)?
    for (order, identifier) in provider.registeredTypeIdentifiers.enumerated() {
      guard let type = UTType(identifier), isAttachable(type) else { continue }
      let candidate = (
        identifier: identifier,
        type: type,
        rank: attachmentRank(type),
        order: order
      )
      if selected == nil ||
        candidate.rank < selected!.rank ||
        (candidate.rank == selected!.rank && candidate.order < selected!.order) {
        selected = candidate
      }
    }
    guard let selected,
      let item = try loadItem(from: provider, typeIdentifier: selected.identifier)
    else {
      return nil
    }
    let name = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let image = item as? UIImage {
      guard let data = image.pngData(), data.count <= limit else {
        throw clipboardError(2)
      }
      return (
        data: data,
        type: .png,
        name: name?.isEmpty == false
          ? name!
          : "clipboard.\(UTType.png.preferredFilenameExtension ?? "png")"
      )
    }
    if let data = item as? Data {
      guard data.count <= limit else { throw clipboardError(2) }
      return (
        data: data,
        type: selected.type,
        name: name?.isEmpty == false ? name! : clipboardName(selected.type)
      )
    }
    let url: URL?
    if let value = item as? URL {
      url = value
    } else if let value = item as? NSURL {
      url = value as URL
    } else {
      url = nil
    }
    if let url, url.isFileURL {
      let data = try readData(from: url, limit: limit)
      let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
      return (
        data: data,
        type: type ?? selected.type,
        name: url.lastPathComponent
      )
    }
    return nil
  }

  private static func loadItem(
    from provider: NSItemProvider,
    typeIdentifier: String
  ) throws -> NSSecureCoding? {
    let semaphore = DispatchSemaphore(value: 0)
    let state = ClipboardLoadState()
    provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
      state.item = item
      state.error = error
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + 15) == .success else {
      throw clipboardError(3, "读取剪贴板超时")
    }
    if let error = state.error { throw error }
    return state.item
  }

  private static func readData(from url: URL, limit: Int) throws -> Data {
    let accessing = url.startAccessingSecurityScopedResource()
    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
    let values = try url.resourceValues(forKeys: [
      .fileSizeKey,
      .isDirectoryKey,
    ])
    guard values.isDirectory != true else {
      throw clipboardError(1, "暂不支持发送文件夹")
    }
    guard (values.fileSize ?? 0) <= limit else { throw clipboardError(2) }
    guard let stream = InputStream(url: url) else {
      throw clipboardError(3, "无法读取剪贴板文件")
    }
    stream.open()
    defer { stream.close() }
    var contents = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while true {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count < 0 {
        throw stream.streamError ?? clipboardError(3, "无法读取剪贴板文件")
      }
      if count == 0 { break }
      guard contents.count + count <= limit else { throw clipboardError(2) }
      contents.append(contentsOf: buffer.prefix(count))
    }
    return contents
  }

  private static func isAttachable(_ type: UTType) -> Bool {
    if type.conforms(to: .text) ||
      type.conforms(to: .html) ||
      type.conforms(to: .rtf) ||
      type.conforms(to: .rtfd) ||
      type.conforms(to: .webArchive) {
      return false
    }
    if type.conforms(to: .image) ||
      type.conforms(to: .movie) ||
      type.conforms(to: .audio) ||
      type.conforms(to: .pdf) ||
      type.conforms(to: .archive) ||
      type.conforms(to: .spreadsheet) ||
      type.conforms(to: .presentation) {
      return true
    }
    return type.conforms(to: .content) && type.preferredMIMEType != nil
  }

  private static func attachmentRank(_ type: UTType) -> Int {
    if let index = clipboardTypeOrder.firstIndex(of: type.identifier) {
      return index
    }
    if type.conforms(to: .image) { return 20 }
    if type.conforms(to: .movie) { return 30 }
    if type.conforms(to: .audio) { return 40 }
    if type.conforms(to: .pdf) { return 50 }
    return 60
  }

  private static func clipboardName(_ type: UTType) -> String {
    "clipboard.\(type.preferredFilenameExtension ?? "bin")"
  }

  private static func clipboardError(
    _ code: Int,
    _ message: String = "剪贴板附件超过 64MB 限制"
  ) -> NSError {
    NSError(
      domain: "clipboard",
      code: code,
      userInfo: [NSLocalizedDescriptionKey: message]
    )
  }

  private func openFile(arguments: Any?, result: @escaping FlutterResult) {
    guard let values = arguments as? [String: Any],
      let path = values["path"] as? String,
      let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
      let controller = activeViewController()
    else {
      result(FlutterError(code: "invalid_file", message: "找不到待打开的文件", details: nil))
      return
    }
    let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    let root = cache.appendingPathComponent("matter_open_files").resolvingSymlinksInPath()
    guard file.deletingLastPathComponent().deletingLastPathComponent().path == root.path,
      FileManager.default.fileExists(atPath: file.path)
    else {
      result(FlutterError(code: "invalid_file", message: "文件路径无效", details: nil))
      return
    }
    let document = UIDocumentInteractionController(url: file)
    if let mimeType = values["mimeType"] as? String,
      !mimeType.isEmpty,
      mimeType != "application/octet-stream",
      let type = UTType(mimeType: mimeType) {
      document.uti = type.identifier
    } else if !file.pathExtension.isEmpty,
      let type = UTType(filenameExtension: file.pathExtension) {
      document.uti = type.identifier
    }
    openFileController = document
    result(document.presentOpenInMenu(
      from: CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1, height: 1),
      in: controller.view, animated: true
    ))
  }

  private func saveFile(arguments: Any?, result: @escaping FlutterResult) {
    guard pendingFileSaveResult == nil else {
      result(FlutterError(code: "save_in_progress", message: "已有文件保存请求正在处理", details: nil))
      return
    }
    guard
      let values = arguments as? [String: Any],
      let path = values["path"] as? String,
      FileManager.default.fileExists(atPath: path),
      let controller = activeViewController()
    else {
      result(FlutterError(code: "invalid_file", message: "找不到待保存的下载文件", details: nil))
      return
    }

    let picker = UIDocumentPickerViewController(
      url: URL(fileURLWithPath: path),
      in: .exportToService
    )
    picker.delegate = self
    pendingFileSaveResult = result
    controller.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
    finishFileSave(saved: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishFileSave(saved: true)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishFileSave(saved: false)
  }

  private func finishFileSave(saved: Bool) {
    let result = pendingFileSaveResult
    pendingFileSaveResult = nil
    result?(saved)
  }

  private func activeViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard let window = scenes.first(where: { $0.activationState == .foregroundActive })?
      .windows.first(where: { $0.isKeyWindow })
    else {
      return nil
    }
    return window.rootViewController
  }
}
