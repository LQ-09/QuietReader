import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let reader = Reader()
    var window: NSWindow!
    private var captureKey: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let arguments = CommandLine.arguments
        let size = NSSize(width: 1220, height: 850)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "QuietReader"; window.minSize = NSSize(width: 850, height: 570)
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = NSHostingView(rootView: ReaderView(reader: reader))
        if let displayIndex = arguments.firstIndex(of: "--display-name"), arguments.indices.contains(displayIndex + 1),
           let screen = NSScreen.screens.first(where: { $0.localizedName == arguments[displayIndex + 1] }) {
            let visible = screen.visibleFrame
            window.setFrame(NSRect(x: visible.midX - min(size.width, visible.width - 60)/2,
                y: visible.midY - min(size.height, visible.height - 60)/2,
                width: min(size.width, visible.width - 60), height: min(size.height, visible.height - 60)), display: true)
        } else { window.center() }
        let main = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 QuietReader", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 QuietReader", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 QuietReader", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; main.addItem(appItem)
        let file = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.submenu = fileMenu
        main.addItem(file)
        let edit = NSMenuItem(); edit.title = "编辑"; let editMenu = NSMenu(title: "编辑")
        for (name, action, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        edit.submenu = editMenu; main.addItem(edit); NSApp.mainMenu = main
        reader.deskPasteTest = arguments.contains("--desk-paste-test")
            || (Bundle.main.object(forInfoDictionaryKey: "DeskPreviewOnly") as? Bool == true)
        if let i = arguments.firstIndex(of: "--desk-list"), arguments.indices.contains(i + 1) {
            try? DeskCamera.describeDevices().write(toFile: arguments[i + 1], atomically: true, encoding: .utf8)
        }
        if reader.deskCameraEnabled {
            captureKey = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, event.keyCode == kVK_F7,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
                if !event.isARepeat { self.reader.photographDesk() }
                return nil
            }
        }
        if let index = arguments.firstIndex(of: "--pdf"), arguments.indices.contains(index + 1) { reader.open(URL(fileURLWithPath: arguments[index + 1])) }
        else if let last = UserDefaults.standard.string(forKey: "lastPDF") { reader.open(URL(fileURLWithPath: last)) }
        window.makeKeyAndOrderFront(nil)
    }
    func application(_ sender: NSApplication, openFiles filenames: [String]) { if let path = filenames.first { reader.open(URL(fileURLWithPath: path)) }; sender.reply(toOpenOrPrint: .success) }
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        reader.discardSession()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard reader.hasPendingWork else { return .terminateNow }
        Task {
            await reader.finishPendingWork()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let captureKey { NSEvent.removeMonitor(captureKey) }
        reader.discardSession()
    }
}

@main struct QuietReaderMain {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate(); application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
