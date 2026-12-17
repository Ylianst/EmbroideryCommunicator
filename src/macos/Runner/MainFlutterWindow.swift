import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers
import desktop_multi_window

class MainFlutterWindow: NSWindow {
  private var formatSavePanel: FormatSavePanel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    formatSavePanel = FormatSavePanel(
      window: self, messenger: flutterViewController.engine.binaryMessenger)

    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      RegisterGeneratedPlugins(registry: controller)
    }

    super.awakeFromNib()
  }
}

/// A save panel with a pop-up button for the file format, which file_selector
/// does not have on macOS. Called from lib/ui/save_design.dart.
private class FormatSavePanel: NSObject {
  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private var panel: NSSavePanel?
  private var types: [UTType] = []

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(
      name: "embroidery_communicator/save_panel", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "save", let self = self else {
        return result(FlutterMethodNotImplemented)
      }
      self.save(call.arguments as? [String: Any] ?? [:], result)
    }
  }

  /// Answers with the path and the number of the format, or nil if cancelled.
  private func save(_ arguments: [String: Any], _ result: @escaping FlutterResult) {
    let extensions = arguments["extensions"] as? [String] ?? []
    let labels = arguments["labels"] as? [String] ?? extensions
    types = extensions.compactMap { UTType(filenameExtension: $0) }
    guard let window = window, panel == nil, !types.isEmpty,
      types.count == labels.count
    else {
      return result(
        FlutterError(code: "unavailable", message: "No save panel", details: nil))
    }

    let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
    popUp.addItems(withTitles: labels)
    popUp.target = self
    popUp.action = #selector(formatChosen(_:))
    let title = NSTextField(labelWithString: arguments["formatTitle"] as? String ?? "")
    popUp.setAccessibilityLabel(title.stringValue)
    let row = NSStackView(views: [title, popUp])
    row.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
    row.frame.size = row.fittingSize

    let panel = NSSavePanel()
    panel.isExtensionHidden = false
    panel.allowedContentTypes = [types[0]]
    panel.nameFieldStringValue = arguments["name"] as? String ?? ""
    panel.accessoryView = row
    self.panel = panel
    panel.beginSheetModal(for: window) { [weak self] response in
      self?.panel = nil
      if response == .OK, let path = panel.url?.path {
        result(["path": path, "format": popUp.indexOfSelectedItem])
      } else {
        result(nil)
      }
    }
  }

  /// The panel gives the name the extension of the type it allows.
  @objc private func formatChosen(_ sender: NSPopUpButton) {
    panel?.allowedContentTypes = [types[sender.indexOfSelectedItem]]
  }
}
