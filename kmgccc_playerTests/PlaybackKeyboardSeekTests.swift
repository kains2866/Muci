import AppKit
import SwiftUI
import XCTest
@testable import kmgccc_player

@MainActor
final class PlaybackKeyboardSeekTests: XCTestCase {
    func testPlaybackArrowsMoveTheTextCaretIncludingKeyRepeats() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        editor.string = "1.25"
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 2, length: 0))

        let left = try keyEvent(123, characters: "\u{F702}", window: window)
        XCTAssertTrue(AppDelegate.routePlaybackKeyToTextInput(left, in: window))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 0))
        let right = try keyEvent(124, characters: "\u{F703}", window: window, isARepeat: true)
        XCTAssertTrue(AppDelegate.routePlaybackKeyToTextInput(right, in: window))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))

        let space = try keyEvent(49, characters: " ", window: window)
        XCTAssertTrue(AppDelegate.routePlaybackKeyToTextInput(space, in: window))
        XCTAssertEqual(editor.string, "1. 25")
        XCTAssertTrue(AppDelegate.routePlaybackKeyToTextInput(
            try keyEvent(123, characters: "\u{F702}", window: window, modifiers: .command), in: window))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertTrue(AppDelegate.routePlaybackKeyToTextInput(
            try keyEvent(124, characters: "\u{F703}", window: window, modifiers: .shift), in: window))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 1))

        window.makeFirstResponder(nil)
        XCTAssertFalse(AppDelegate.routePlaybackKeyToTextInput(left, in: window))
    }

    func testVolumeArrowsStepClampAndRepeat() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        XCTAssertEqual(try XCTUnwrap(volumeDestination(126, in: window)), 0.55, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(volumeDestination(125, in: window)), 0.45, accuracy: 0.0001)
        XCTAssertEqual(try volumeDestination(126, in: window, volume: 0.98, isARepeat: true), 1)
        XCTAssertEqual(try volumeDestination(125, in: window, volume: 0.02), 0)
    }

    func testPlaybackShortcutsStayWithAnAttachedSheet() throws {
        let window = volumeShortcutWindow()
        let responder = RecordingKeyResponder()
        window.contentView = responder
        XCTAssertTrue(window.makeFirstResponder(responder))
        defer { window.close() }

        let space = try keyEvent(49, characters: " ", window: window)
        let right = try keyEvent(124, characters: "\u{F703}", window: window)
        let tab = try keyEvent(48, characters: "\t", window: window)

        XCTAssertFalse(AppDelegate.routePlaybackShortcutToSheet(space, in: window))
        window.isSheetForTest = true
        XCTAssertTrue(AppDelegate.routePlaybackShortcutToSheet(space, in: window))
        XCTAssertTrue(AppDelegate.routePlaybackShortcutToSheet(right, in: window))
        XCTAssertFalse(AppDelegate.routePlaybackShortcutToSheet(tab, in: window))
        XCTAssertEqual(responder.handledKeyCodes, [49, 124])
    }

    func testVolumeArrowsRespectSettingAndSourceCapabilityOnEveryKey() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        XCTAssertNotNil(try volumeDestination(126, in: window))
        XCTAssertNil(try volumeDestination(126, in: window, target: .system))
        XCTAssertNil(try volumeDestination(125, in: window, isVolumeControlEnabled: false))
        XCTAssertNotNil(try volumeDestination(126, in: window))
    }

    func testVolumeShortcutRequiresAnActiveAppAndKeyWindow() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        XCTAssertNil(try volumeDestination(126, in: window, isAppActive: false))
        window.isKeyWindowForTest = false
        XCTAssertNil(try volumeDestination(125, in: window))
        window.isKeyWindowForTest = true
        window.isSheetForTest = true
        XCTAssertNil(try volumeDestination(126, in: window))
        window.isSheetForTest = false
        window.identifier = SettingsWindowMarker.identifier
        let settingsVolume = try volumeDestination(126, in: window, isMainWindow: false)
        XCTAssertEqual(try XCTUnwrap(settingsVolume), 0.55, accuracy: 0.0001)
    }

    func testVolumeArrowsWorkWithTheMainPlaylistTableAndYieldToAuxiliaryTables() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        let table = NSTableView()
        let rows = TableRows()
        table.dataSource = rows
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title")))
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        window.contentView = tableScroll
        table.reloadData()
        XCTAssertTrue(window.makeFirstResponder(table))
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(window.firstResponder === table)

        XCTAssertEqual(try XCTUnwrap(volumeDestination(126, in: window)), 0.55, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(volumeDestination(125, in: window)), 0.45, accuracy: 0.0001)
        XCTAssertNil(try volumeDestination(126, in: window, isMainWindow: false))
        XCTAssertNil(try volumeDestination(125, in: window, isMainWindow: false))
        withExtendedLifetime(rows) {}
    }

    func testVolumeArrowsWorkWithFocusOnAHostedPlaylistRow() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        let table = NSTableView()
        let cell = NSTableCellView()
        let host = NSHostingView(rootView: Button("Play") {})
        window.contentView = table
        table.addSubview(cell)
        cell.addSubview(host)
        XCTAssertTrue(window.makeFirstResponder(host))
        XCTAssertTrue(window.firstResponder === host)
        let focusedRow = NSAccessibilityElement()
        focusedRow.setAccessibilityRole(.row)
        window.focusedElementForTest = focusedRow

        XCTAssertEqual(try XCTUnwrap(volumeDestination(126, in: window)), 0.55, accuracy: 0.0001)
        XCTAssertNil(try volumeDestination(126, in: window, isMainWindow: false))
    }

    func testVolumeArrowsYieldToFocusedTextInputsAndValueControls() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        let editor = NSTextView()
        let slider = FocusableSlider()
        for responder in [editor, slider] as [NSView] {
            window.contentView = responder
            XCTAssertTrue(window.makeFirstResponder(responder))
            XCTAssertTrue(window.firstResponder === responder)
            XCTAssertNil(try volumeDestination(126, in: window))
            XCTAssertNil(try volumeDestination(125, in: window))
        }
    }

    func testVolumeArrowsYieldToFocusedControlInsideSwiftUIHost() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        let host = NSHostingView(rootView: EmptyView())
        window.contentView = host
        XCTAssertTrue(window.makeFirstResponder(host))
        XCTAssertTrue(window.firstResponder === host)
        XCTAssertNotNil(try volumeDestination(126, in: window))

        let focusedControl = NSAccessibilityElement()
        focusedControl.setAccessibilityRole(.slider)
        window.focusedElementForTest = focusedControl
        XCTAssertNil(try volumeDestination(126, in: window))
        XCTAssertNil(try volumeDestination(125, in: window))
    }

    func testVolumeShortcutLeavesModifiedArrowsAndSeekKeysAlone() throws {
        let window = volumeShortcutWindow()
        defer { window.close() }
        for modifier: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
            XCTAssertNil(try volumeDestination(126, in: window, modifiers: modifier))
        }
        XCTAssertNil(try volumeDestination(123, in: window))
        XCTAssertNil(try volumeDestination(124, in: window))
    }

    private func volumeShortcutWindow() -> VolumeShortcutWindow {
        let window = VolumeShortcutWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
            styleMask: .titled, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    private func volumeDestination(
        _ keyCode: UInt16,
        in window: NSWindow,
        isMainWindow: Bool = true,
        target: AppSettings.VolumeControlTarget = .app,
        isAppActive: Bool = true,
        isVolumeControlEnabled: Bool = true,
        volume: Double = 0.5,
        modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false
    ) throws -> Double? {
        let characters = [123: "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}"]
        let key = try keyEvent(keyCode, characters: XCTUnwrap(characters[Int(keyCode)]),
                               window: window, modifiers: modifiers, isARepeat: isARepeat)
        return AppDelegate.keyboardVolumeDestination(
            for: key, in: window, mainWindow: isMainWindow ? window : nil,
            isAppActive: isAppActive, volumeControlTarget: target,
            isVolumeControlEnabled: isVolumeControlEnabled, currentVolume: volume
        )
    }

    private final class VolumeShortcutWindow: NSWindow {
        var isKeyWindowForTest = true
        var isSheetForTest = false
        var focusedElementForTest: Any?

        override var isKeyWindow: Bool { isKeyWindowForTest }
        override var isSheet: Bool { isSheetForTest }
        override var accessibilityFocusedUIElement: Any? {
            focusedElementForTest ?? super.accessibilityFocusedUIElement
        }
    }

    private final class TableRows: NSObject, NSTableViewDataSource {
        func numberOfRows(in tableView: NSTableView) -> Int { 2 }
    }

    private final class FocusableSlider: NSSlider {
        override var acceptsFirstResponder: Bool { true }
    }

    private final class RecordingKeyResponder: NSView {
        var handledKeyCodes: [UInt16] = []
        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            handledKeyCodes.append(event.keyCode)
        }
    }

    private func keyEvent(
        _ keyCode: UInt16,
        characters: String,
        window: NSWindow,
        modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: isARepeat, keyCode: keyCode))
    }

    func testRapidSameDirectionTapsAccelerateToThirtySeconds() {
        var acceleration = PlaybackSeekAcceleration()
        let times = stride(from: 0.0, through: 1.0, by: 0.2)
        let steps = times.map {
            acceleration.nextStep(direction: .forward, at: $0)
        }

        XCTAssertEqual(steps.map(\.seconds), [3, 6, 10, 15, 20, 30])
        XCTAssertFalse(steps[0].continuesFromPreviousTarget)
        XCTAssertTrue(steps.dropFirst().allSatisfy(\.continuesFromPreviousTarget))
    }

    func testDirectionChangeOrSlowTapRestartsAtThreeSeconds() {
        var acceleration = PlaybackSeekAcceleration()

        _ = acceleration.nextStep(direction: .forward, at: 10)
        let changedDirection = acceleration.nextStep(direction: .backward, at: 10.2)
        let slowTap = acceleration.nextStep(direction: .backward, at: 11)

        XCTAssertEqual(changedDirection.seconds, 3)
        XCTAssertFalse(changedDirection.continuesFromPreviousTarget)
        XCTAssertEqual(slowTap.seconds, 3)
        XCTAssertFalse(slowTap.continuesFromPreviousTarget)
    }
}
