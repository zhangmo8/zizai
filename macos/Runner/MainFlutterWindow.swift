import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 无边框整窗：内容一直铺到标题栏区域，红黄绿按钮浮在内容上。
    // Flutter 侧在顶部让出 30pt（app.dart `_MacWindowChrome`）。
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    if #available(macOS 11.0, *) {
      titlebarSeparatorStyle = .none
    }
    styleMask.insert(.fullSizeContentView)
    minSize = NSSize(width: 960, height: 620)
    backgroundColor = NSColor.windowBackgroundColor

    RegisterGeneratedPlugins(registry: flutterViewController)

    let openPathChannel = FlutterMethodChannel(
      name: "dev.zizai/open_path",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    openPathChannel.setMethodCallHandler { call, result in
      guard call.method == "openPath" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let arguments = call.arguments as? [String: Any],
        let path = arguments["path"] as? String
      else {
        result(FlutterError(code: "bad_argument", message: "path 缺失", details: nil))
        return
      }
      let opened = NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
      if opened {
        result(true)
      } else {
        result(FlutterError(code: "open_failed", message: "无法打开目录", details: path))
      }
    }

    super.awakeFromNib()
  }
}
