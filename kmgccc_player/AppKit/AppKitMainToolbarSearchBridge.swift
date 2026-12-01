//
//  AppKitMainToolbarSearchBridge.swift
//  myPlayer2
//
//  Target-action and delegate bridge for the main toolbar search controls.
//

import AppKit

@MainActor
protocol AppKitMainToolbarSearchBridgeDelegate: AnyObject {
    func toolbarSearchBridge(
        _ bridge: AppKitMainToolbarSearchBridge,
        didChangeText text: String,
        generation: Int
    )

    func toolbarSearchBridgeDidBeginEditing(
        _ bridge: AppKitMainToolbarSearchBridge,
        generation: Int
    )

    func toolbarSearchBridge(
        _ bridge: AppKitMainToolbarSearchBridge,
        didSelectHistoryRange range: PlaybackHistorySearchRange,
        generation: Int
    )
}

@MainActor
final class AppKitMainToolbarSearchBridge: NSObject, NSSearchFieldDelegate {
    private final class HistoryRangePayload: NSObject {
        let range: PlaybackHistorySearchRange
        let generation: Int

        init(range: PlaybackHistorySearchRange, generation: Int) {
            self.range = range
            self.generation = generation
        }
    }

    // The main toolbar controller owns this helper. AppKit controls target it,
    // and the weak delegate prevents the bridge from retaining the controller.
    weak var delegate: AppKitMainToolbarSearchBridgeDelegate?

    private weak var searchItem: NSSearchToolbarItem?
    private var searchField: NSSearchField? { searchItem?.searchField }

    var currentText: String? {
        searchField?.stringValue
    }

    func makeToolbarItem(
        isHistoryMode: Bool,
        generation: Int
    ) -> NSToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: AppKitMainToolbarController.Identifier.search)
        item.label = "搜索歌曲"
        item.paletteLabel = item.label
        item.toolTip = item.label
        item.preferredWidthForSearchField = isHistoryMode ? 216 : 176
        item.resignsFirstResponderWithCancel = false
        let field = item.searchField
        field.placeholderString = "在播放列表中搜索"
        field.sendsSearchStringImmediately = true
        if isHistoryMode {
            field.searchMenuTemplate = makeHistorySearchRangeMenu(generation: generation)
        }
        attach(to: item, generation: generation)
        return item
    }

    func attach(to item: NSToolbarItem, generation: Int) {
        guard let item = item as? NSSearchToolbarItem,
              item.itemIdentifier == AppKitMainToolbarController.Identifier.search else { return }
        searchItem = item
        let field = item.searchField
        field.tag = generation
        field.target = self
        field.action = #selector(handleSearchChange(_:))
        field.delegate = self
        if let menu = field.searchMenuTemplate?.copy() as? NSMenu {
            for menuItem in menu.items {
                guard let payload = menuItem.representedObject as? HistoryRangePayload else { continue }
                menuItem.representedObject = HistoryRangePayload(range: payload.range, generation: generation)
                menuItem.target = self
                menuItem.action = #selector(handleHistorySearchRangeMenuItem(_:))
            }
            field.searchMenuTemplate = menu
        }
    }

    func detachControls(in item: NSToolbarItem) {
        guard let item = item as? NSSearchToolbarItem,
              item.itemIdentifier == AppKitMainToolbarController.Identifier.search else { return }
        let field = item.searchField
        if field.target === self {
            field.target = nil
            field.action = nil
        }
        if field.delegate === self {
            field.delegate = nil
        }
        if let menu = field.searchMenuTemplate?.copy() as? NSMenu {
            for menuItem in menu.items where menuItem.target === self {
                menuItem.target = nil
                menuItem.action = nil
            }
            field.searchMenuTemplate = menu
        }
        if searchItem === item {
            resetReferences()
        }
    }

    func resetReferences() {
        searchItem = nil
    }

    func sync(
        text: String,
        placeholder: String,
        historyRange: PlaybackHistorySearchRange?
    ) {
        guard let searchField else { return }
        if searchField.stringValue != text {
            searchField.stringValue = text
        }
        searchField.placeholderString = placeholder
        if let historyRange {
            syncHistoryRangePresentation(historyRange)
        }
    }

    func syncPlaceholder(_ placeholder: String) {
        searchField?.placeholderString = placeholder
    }

    func syncHistoryRangePresentation(_ range: PlaybackHistorySearchRange) {
        guard let field = searchField, let template = field.searchMenuTemplate else { return }
        let current = template.items.first(where: { $0.state == .on })?.representedObject as? HistoryRangePayload
        guard current?.range != range, let menu = template.copy() as? NSMenu else { return }
        for item in menu.items {
            let itemRange = (item.representedObject as? HistoryRangePayload)?.range
            item.state = itemRange == range ? .on : .off
        }
        field.searchMenuTemplate = menu
    }

    func resignFocusIfNeeded(fallbackWindow: NSWindow?) {
        guard let searchField else { return }
        guard let window = searchField.window ?? fallbackWindow else { return }
        let firstResponder = window.firstResponder
        if firstResponder === searchField || firstResponder === searchField.currentEditor() {
            searchItem?.endSearchInteraction()
        }
    }

    func editingSelection(in window: NSWindow) -> NSRange? {
        guard let searchField, let editor = searchField.currentEditor() as? NSTextView,
              window.firstResponder === editor else { return nil }
        return editor.selectedRange()
    }

    func restoreEditingSelection(_ range: NSRange, in window: NSWindow) {
        guard window.isKeyWindow, let searchItem, let searchField else { return }
        searchItem.beginSearchInteraction()
        guard let editor = searchField.currentEditor() as? NSTextView else { return }
        let length = (searchField.stringValue as NSString).length
        let location = min(range.location, length)
        editor.setSelectedRange(NSRange(location: location, length: min(range.length, length - location)))
    }

    @objc
    private func handleSearchChange(_ sender: NSSearchField) {
        delegate?.toolbarSearchBridge(
            self,
            didChangeText: sender.stringValue,
            generation: sender.tag
        )
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        delegate?.toolbarSearchBridgeDidBeginEditing(self, generation: field.tag)
    }

    @objc
    private func handleHistorySearchRangeMenuItem(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? HistoryRangePayload else { return }
        delegate?.toolbarSearchBridge(
            self,
            didSelectHistoryRange: payload.range,
            generation: payload.generation
        )
    }

    private func makeHistorySearchRangeMenu(generation: Int) -> NSMenu {
        let menu = NSMenu(title: "搜索范围")
        for range in PlaybackHistorySearchRange.allCases {
            let item = NSMenuItem(
                title: range.title,
                action: #selector(handleHistorySearchRangeMenuItem(_:)),
                keyEquivalent: ""
            )
            item.representedObject = HistoryRangePayload(range: range, generation: generation)
            item.target = self
            menu.addItem(item)
        }
        return menu
    }
}
