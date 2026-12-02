import AppKit
import Combine
import Darwin
import PopupKit
import SwiftUI

@main
struct PopupWindowChromeRegressionTests {
    @MainActor
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let panel = AppPopupWindowChrome.makeUtilityPanel(
            title: "Test utility",
            contentSize: NSSize(width: 500, height: 430),
            closable: true
        )
        let protectedPanel = AppPopupWindowChrome.makeUtilityPanel(
            title: "Test progress",
            contentSize: NSSize(width: 600, height: 560),
            closable: false
        )
        let sidebarState = SettingsSidebarState()
        let settings = AppPopupWindowChrome.makeSettingsWindow(
            title: "Test settings", onToggleSidebar: sidebarState.toggle
        )
        let batchEditor = AppPopupWindowChrome.makeBatchEditorWindow(title: "Test batch editor")
        let mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        mainWindow.isReleasedWhenClosed = false
        let standardCloseAction = mainWindow.standardWindowButton(.closeButton)?.action
        var failures: [String] = []

        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for window in [panel, settings, batchEditor] {
                window.appearance = NSAppearance(named: appearance)
                let close = window.standardWindowButton(.closeButton)
                check(close?.isHidden == false && close?.isEnabled == true,
                      "\(window.title) has a native Close button in \(appearance.rawValue)")
                check(standardCloseAction != nil && close?.action == standardCloseAction,
                      "\(window.title) uses the standard close action")
                check(window.contentLayoutRect.height < window.frame.height,
                      "\(window.title) reserves a title-bar band")
                if let close {
                    let bounds = close.convert(close.bounds, to: nil)
                    check(bounds.midX < window.frame.width / 2 && bounds.midY > window.contentLayoutRect.maxY,
                          "\(window.title) keeps Close above and to the left of the content")
                }
            }
        }

        check(panel.contentView?.bounds.size == NSSize(width: 500, height: 430),
              "Utility chrome preserves the requested content size")
        check(!panel.styleMask.contains(.miniaturizable) && !panel.styleMask.contains(.resizable),
              "Fixed utilities do not support minimize or zoom")
        check(panel.standardWindowButton(.miniaturizeButton)?.isEnabled != true &&
              panel.standardWindowButton(.zoomButton)?.isEnabled != true,
              "The unsupported utility controls are disabled")
        check(!protectedPanel.styleMask.contains(.closable),
              "The import progress panel can only dismiss through its own workflow")
        check(protectedPanel.standardWindowButton(.closeButton)?.isEnabled != true,
              "Native Close is disabled for import progress")
        check(settings.styleMask.contains(.resizable) && settings.contentMinSize == NSSize(width: 760, height: 680),
              "Settings supports resizing and preserves its minimum content size")
        check(settings.collectionBehavior.contains(.fullScreenAuxiliary),
              "Settings supports the fullscreen player entry point")
        check(settings.canBecomeKey && !settings.canBecomeMain,
              "Settings can receive keyboard input while preserving the main window")
        check(batchEditor.styleMask.contains([.resizable, .miniaturizable]) &&
              batchEditor.standardWindowButton(.miniaturizeButton)?.isEnabled == true &&
              batchEditor.standardWindowButton(.zoomButton)?.isEnabled == true,
              "The batch editor supports native minimizing and resizing")

        let splitView = NSHostingView(rootView: SettingsSplitView(sidebarState: sidebarState, sidebarWidth: (180, 200, 300)) {
            Text("Categories")
        } detail: {
            Text("General")
        })
        splitView.sizingOptions = []
        settings.contentView = splitView
        settings.orderFront(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        if let accessory = settings.titlebarAccessoryViewControllers.first,
           let zoom = settings.standardWindowButton(.zoomButton) {
            let expanded = accessory.view.convert(accessory.view.bounds, to: nil)
            let trafficLight = zoom.convert(zoom.bounds, to: nil)
            check(accessory.layoutAttribute == .left && expanded.minX >= trafficLight.maxX &&
                  expanded.minX - trafficLight.maxX <= 16 && abs(expanded.midY - trafficLight.midY) < 1,
                  "Settings attaches the sidebar button beside the traffic lights")
            sidebarState.toggle()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            let collapsed = accessory.view.convert(accessory.view.bounds, to: nil)
            check(sidebarState.visibility == .detailOnly && collapsed == expanded,
                  "Collapsing the sidebar preserves the title-bar button position")
            sidebarState.toggle()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            check(sidebarState.visibility == .all && accessory.view.convert(accessory.view.bounds, to: nil) == expanded,
                  "Restoring the sidebar preserves the title-bar button position")
        } else {
            check(false, "Settings offers a sidebar toggle in both states")
        }
        check(splitView.convert(splitView.bounds, to: nil).maxY == settings.frame.height,
              "Settings hosts the split view through the native title bar so it can apply the toolbar inset once")
        if let close = settings.standardWindowButton(.closeButton) {
            check(close.convert(close.bounds, to: nil).midY > settings.contentLayoutRect.maxY,
                  "Settings keeps the traffic lights above the split view content layout")
        }

        let mainDelegate = CloseObserver()
        let panelDelegate = CloseObserver()
        mainWindow.delegate = mainDelegate
        panel.delegate = panelDelegate

        panelDelegate.allowsClose = false
        panel.standardWindowButton(.closeButton)?.performClick(nil)
        check(panelDelegate.requests == 1 && panelDelegate.closes == 0,
              "Native Close consults a utility panel's dismissal guard")

        panelDelegate.allowsClose = true
        panel.performClose(nil)
        check(panelDelegate.requests == 2 && panelDelegate.closes == 1,
              "Native Close runs the utility panel's cleanup once")
        check(mainDelegate.requests == 0 && mainDelegate.closes == 0,
              "Closing a utility panel does not request closing the main window")

        var batchDisappeared = false
        var batchCloseCount = 0
        let batchPresenter = BatchTrackEditWindowPresenter()
        let batchID = UUID()
        let batchLibrary = TestLibraryBinding()
        let headerFixture = BatchHeaderFixtureState()
        let presentedBatch = batchPresenter.present(
            requestID: batchID, libraryGeneration: batchLibrary.$generation, onClose: { batchCloseCount += 1 }
        ) { _ in
            BatchHeaderFixture(state: headerFixture).onDisappear { batchDisappeared = true }
        }
        let duplicate = batchPresenter.present(onClose: { batchCloseCount += 10 }) { _ in Text("Duplicate") }
        check(duplicate === presentedBatch && batchPresenter.requestID == batchID,
              "A second editor request focuses the existing window without replacing its owner")
        batchPresenter.dismiss(requestID: UUID())
        check(batchPresenter.requestID == batchID, "A different request cannot dismiss the window")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        check(headerFixture.wideHeaderFrame.width > 0 && headerFixture.progressFrame.isEmpty,
              "The header lays out before its conditional accessory exists")
        headerFixture.showsProgress = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        check(headerFixture.progressFrame.width > 0 &&
              headerFixture.progressFrame.minX > headerFixture.wideHeaderFrame.midX,
              "The accessory appears in the trailing region after the header updates")
        let narrowActions = [headerFixture.narrowFirstActionFrames, headerFixture.narrowSecondActionFrames]
            .map { frames in
                frames.filter { $0.minX >= 0 && $0.maxX <= 220 && $0.minY > PopupStyle().closeMarginTop }
            }
        check(narrowActions[0].contains { first in
            narrowActions[1].contains { first.maxY <= $0.minY }
        }, "Multiple accessories stack below the title and stay inside a narrow header")
        presentedBatch.performClose(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        check(batchDisappeared && batchCloseCount == 1,
              "Closing the batch editor removes its SwiftUI content and runs cleanup once")
        check(mainDelegate.requests == 0 && mainDelegate.closes == 0,
              "Closing the batch editor leaves the main window open")

        let resumedBatch = batchPresenter.present(
            libraryGeneration: batchLibrary.$generation, onClose: { batchCloseCount += 1 }
        ) { _ in Text("Batch editor for current library") }
        batchLibrary.isPreparing = true
        batchLibrary.isPreparing = false
        check(resumedBatch.isVisible, "A batch editor survives failed library preparation")
        batchLibrary.generation += 1
        check(!resumedBatch.isVisible && batchCloseCount == 2,
              "Releasing a library closes its batch editor and clears the request")

        var appeared = false
        var disappeared = false
        settings.contentView = NSHostingView(rootView: Text("Settings test")
            .onAppear { appeared = true }
            .onDisappear { disappeared = true })
        settings.orderFront(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        settings.performClose(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        check(appeared && disappeared, "Native Close runs the Settings SwiftUI dismissal lifecycle")

        let sessionA = NSObject()
        let sessionB = NSObject()
        let request = SettingsLibraryImportRequest(
            urls: [URL(fileURLWithPath: "/Music/pending-import")],
            session: sessionA,
            generation: 7
        )
        check(request.matches(session: sessionA, generation: 7),
              "The import can proceed in its original session")
        check(!request.matches(session: sessionB, generation: 7),
              "The import cannot target a different session")
        check(!request.matches(session: sessionA, generation: 8),
              "The import cannot survive a generation change")
        check(!request.matches(session: nil, generation: 8),
              "The import cannot proceed after session release")

        let library = TestLibraryBinding()
        let retainedSettings = AppPopupWindowChrome.makeSettingsWindow(title: "Library switch test")
        let retainedDelegate = CloseObserver()
        retainedSettings.delegate = retainedDelegate
        let observation = AppPopupWindowChrome.closeSettingsOnLibraryRelease(
            retainedSettings, generation: library.$generation
        )
        retainedSettings.orderFront(nil)
        library.isPreparing = true
        library.isPreparing = false
        check(retainedSettings.isVisible && retainedDelegate.closes == 0,
              "Failed preparation leaves the original Settings window open")

        let importSheet = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        importSheet.isReleasedWhenClosed = false
        var sheetResult: NSApplication.ModalResponse?
        retainedSettings.beginSheet(importSheet) { sheetResult = $0 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        check(retainedSettings.attachedSheet === importSheet, "The import confirmation is attached before release")
        retainedDelegate.allowsClose = false
        library.generation += 1
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        check(sheetResult == .cancel && retainedSettings.attachedSheet == nil,
              "Releasing the library cancels the attached confirmation")
        check(!retainedSettings.isVisible && retainedDelegate.closes == 1,
              "Releasing the library closes its Settings window once")
        withExtendedLifetime(observation) {}

        if !failures.isEmpty {
            failures.forEach { print("FAIL: \($0)") }
            exit(EXIT_FAILURE)
        }
        print("Popup window chrome regression passed")
    }
}

@MainActor
private final class BatchHeaderFixtureState: ObservableObject {
    @Published var showsProgress = false
    var wideHeaderFrame = CGRect.zero
    var progressFrame = CGRect.zero
    var narrowFirstActionFrames: [CGRect] = []
    var narrowSecondActionFrames: [CGRect] = []
}

private struct BatchHeaderFixture: View {
    @ObservedObject var state: BatchHeaderFixtureState

    var body: some View {
        VStack {
            PopupHeader(title: "Batch editor", subtitle: "Track 1 of 2", systemImage: "music.note.list") {
                if state.showsProgress {
                    ProgressView().controlSize(.small)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("batchHeader")) } action: {
                            state.progressFrame = $0
                        }
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("batchHeader")) } action: {
                state.wideHeaderFrame = $0
            }
            .coordinateSpace(name: "batchHeader")
            PopupHeader(title: "No optional content")
            PopupHeader(title: "With close", onClose: {})
            PopupHeader(title: "Multiple accessory children", subtitle: "Line one\nLine two") {
                Button("First Long Action") {}
                    .frame(width: 100)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("narrowHeader")) } action: {
                        state.narrowFirstActionFrames.append($0)
                    }
                Button("Second Long Action") {}
                    .frame(width: 100)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("narrowHeader")) } action: {
                        state.narrowSecondActionFrames.append($0)
                    }
            }
            .frame(width: 220)
            .coordinateSpace(name: "narrowHeader")
        }
    }
}

@MainActor
private final class TestLibraryBinding {
    @Published var generation: UInt64 = 7
    @Published var isPreparing = false
}

@MainActor
private final class CloseObserver: NSObject, NSWindowDelegate {
    var allowsClose = true
    var requests = 0
    var closes = 0

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requests += 1
        return allowsClose
    }

    func windowWillClose(_ notification: Notification) {
        closes += 1
    }
}
