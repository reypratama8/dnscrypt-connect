import AppKit
import Combine
import SwiftUI

@MainActor
final class DockController: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var isHidden = false
    private weak var mainWindow: NSWindow?
    private lazy var dockArtwork: NSImage? = {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }()
    private var systemSessionEnding = false
    private var finishing = false
    private var canTerminate = false
    var prepareToQuit: (() async throws -> Void)?
    var showQuitError: ((String) -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        drawDockArtwork()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(sessionWillEnd), name: NSWorkspace.willPowerOffNotification, object: nil
        )
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        drawDockArtwork()
    }

    private func drawDockArtwork() {
        guard !isHidden, NSApp.activationPolicy() == .regular, let dockArtwork else { return }
        NSApp.applicationIconImage = dockArtwork
        let tile = NSApp.dockTile
        let imageView = tile.contentView as? NSImageView
            ?? NSImageView(frame: NSRect(origin: .zero, size: tile.size))
        imageView.frame.size = tile.size
        imageView.image = dockArtwork
        imageView.imageScaling = .scaleProportionallyUpOrDown
        tile.contentView = imageView
        tile.display()
    }

    func attach(to window: NSWindow) {
        mainWindow = window
        let closeButton = window.standardWindowButton(.closeButton)
        closeButton?.target = self
        closeButton?.action = #selector(hideWindow)
    }

    @objc func hideWindow() {
        guard let mainWindow else { return }
        isHidden = true
        mainWindow.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    @discardableResult
    func showWindow() -> Bool {
        NSApp.setActivationPolicy(.regular)
        isHidden = false
        guard let mainWindow else { return false }
        if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
        mainWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
        drawDockArtwork()
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        !showWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !systemSessionEnding, !canTerminate, let prepareToQuit else { return .terminateNow }
        if finishing { return .terminateCancel }
        finishing = true
        Task { @MainActor in
            do {
                try await prepareToQuit()
                canTerminate = true
                sender.terminate(nil)
            } catch {
                finishing = false
                showQuitError?(error.localizedDescription)
                showWindow()
            }
        }
        return .terminateCancel
    }

    @objc private func sessionWillEnd() {
        systemSessionEnding = true
    }
}

struct DockWindow: NSViewRepresentable {
    let controller: DockController

    func makeNSView(context: Context) -> WindowObserver {
        let view = WindowObserver()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: WindowObserver, context: Context) {}

    final class WindowObserver: NSView {
        weak var controller: DockController?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { controller?.attach(to: window) }
        }
    }
}
