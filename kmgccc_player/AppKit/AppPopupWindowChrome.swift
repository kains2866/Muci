import AppKit
import Combine
import SwiftUI

@MainActor
enum AppPopupWindowChrome {
    static func makeUtilityPanel(title: String, contentSize: NSSize, closable: Bool) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: closable ? [.titled, .closable] : [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        return panel
    }

    static func makeSettingsWindow(title: String, onToggleSidebar: (() -> Void)? = nil) -> NSWindow {
        let size = NSSize(width: 760, height: 680)
        let window = SettingsPopupPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.contentMinSize = size
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        if let onToggleSidebar {
            window.installSidebarControl(onToggleSidebar: onToggleSidebar)
        }
        return window
    }

    static func makeBatchEditorWindow(title: String) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 812),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titleVisibility = .hidden
        window.contentMinSize = NSSize(width: 1000, height: 640)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return window
    }

    static func closeSettingsOnLibraryRelease(
        _ window: NSWindow, generation: Published<UInt64>.Publisher
    ) -> AnyCancellable {
        generation.dropFirst().first().sink { [weak window] _ in
            guard let window else { return }
            if let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: .cancel)
            }
            window.close()
        }
    }
}

@MainActor
final class BatchTrackEditWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = BatchTrackEditWindowPresenter()

    private(set) var requestID: UUID?
    private var window: NSWindow?
    private var onClose: (() -> Void)?
    private var libraryReleaseObservation: AnyCancellable?

    @discardableResult
    func present<Content: View>(
        requestID: UUID = UUID(),
        libraryGeneration: Published<UInt64>.Publisher? = nil,
        onClose: @escaping () -> Void,
        @ViewBuilder content: (_ requestClose: @escaping () -> Void) -> Content
    ) -> NSWindow {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            (window.attachedSheet ?? window).makeKeyAndOrderFront(nil)
            return window
        }

        let window = AppPopupWindowChrome.makeBatchEditorWindow(
            title: NSLocalizedString("批量编辑歌曲信息", comment: "Batch track editor window title")
        )
        let hosting = NSHostingView(rootView: content { [weak window] in window?.performClose(nil) })
        hosting.sizingOptions = []
        window.contentView = hosting
        window.delegate = self
        window.center()
        self.requestID = requestID
        self.window = window
        self.onClose = onClose
        libraryReleaseObservation = libraryGeneration?.dropFirst().first().sink { [weak self] _ in
            self?.dismiss(requestID: requestID)
        }
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func dismiss(requestID: UUID) {
        guard self.requestID == requestID, let window else { return }
        if let sheet = window.attachedSheet {
            window.endSheet(sheet, returnCode: .cancel)
        }
        window.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.attachedSheet == nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow, closedWindow === window else { return }
        let completion = onClose
        onClose = nil
        libraryReleaseObservation = nil
        requestID = nil
        window = nil
        closedWindow.contentView = nil
        completion?()
    }
}

@MainActor
private final class SettingsPopupPanel: NSPanel {
    func installSidebarControl(onToggleSidebar: @escaping () -> Void) {
        let accessory = NSTitlebarAccessoryViewController()
        let view = NSHostingView(rootView: SettingsSidebarTitlebarButton(action: onToggleSidebar))
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: 48, height: 52)
        accessory.view = view
        accessory.layoutAttribute = .left
        let toolbar = NSToolbar(identifier: "miuz.Settings")
        toolbar.displayMode = .iconOnly
        toolbar.insertItem(withItemIdentifier: .flexibleSpace, at: 0)
        self.toolbar = toolbar
        addTitlebarAccessoryViewController(accessory)
    }

    override func close() {
        contentView = nil
        super.close()
    }
}

private struct SettingsSidebarTitlebarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("menu.toggle_sidebar", systemImage: "sidebar.left")
                .labelStyle(.iconOnly)
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(maxHeight: .infinity)
    }
}
