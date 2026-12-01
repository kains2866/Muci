import AppKit
import Combine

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

    static func makeSettingsWindow(title: String) -> NSWindow {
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
private final class SettingsPopupPanel: NSPanel {
    override func close() {
        contentView = nil
        super.close()
    }
}
