import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 标题栏融合（Notion 风，安静克制）：透明标题栏 + 隐藏标题文字，
    // 背景拖拽可移动窗口。交通灯按钮仍由系统渲染与处理，交互不受影响；
    // 不加自定义标题文字。背景色先取侧栏底色（亮/暗跟随系统外观），
    // 避免启动时标题栏区域与侧栏出现色差闪烁。
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.isMovableByWindowBackground = true
    if #available(macOS 10.14, *) {
      self.backgroundColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // 暗色 = 0x202020（bg-sidebar dark），亮色 = 0xF7F7F5（bg-sidebar light）。
        return dark
          ? NSColor(srgbRed: 0x20 / 255.0, green: 0x20 / 255.0, blue: 0x20 / 255.0, alpha: 1)
          : NSColor(srgbRed: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xF5 / 255.0, alpha: 1)
      }
    }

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
