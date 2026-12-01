//
//  SettingsWindowMarker.swift
//  myPlayer2
//
//  kmgccc_player - Owns and identifies the native Settings window.
//

import AppKit
import Combine
import MotionKit
import SwiftData
import SwiftUI

@MainActor
enum SettingsWindowMarker {
    static let identifier = NSUserInterfaceItemIdentifier("kmgccc_player.settings")
}

struct SettingsWindowDestination: Equatable {
    let id = UUID()
    let category: SettingsCategory?
    let anchor: String?
}

@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = SettingsWindowPresenter()

    @Published private(set) var isPresented = false
    @Published private(set) var destination: SettingsWindowDestination?
    weak var appSession: AppSessionHost?
    private var window: NSWindow?
    private var libraryReleaseObservation: AnyCancellable?
    private var closesAfterSheet = false

    private override init() {
        super.init()
    }

    func present(category: SettingsCategory? = nil, anchor: String? = nil) {
        guard let appSession, !appSession.isLibraryTransitioning else { return }
        if let window {
            if window.attachedSheet == nil, category != nil || anchor != nil {
                destination = SettingsWindowDestination(category: category, anchor: anchor)
            }
            show(window)
            return
        }
        guard let library = appSession.libraryVM, let player = appSession.playerVM,
              let playback = appSession.playbackCoordinator, let lyrics = appSession.lyricsVM,
              let ledMeter = appSession.ledMeterProvider, let caches = appSession.cacheServices,
              let importEnrichment = appSession.importEnrichmentService, let skinManager = appSession.skinManager
        else { return }

        if category != nil || anchor != nil {
            destination = SettingsWindowDestination(category: category, anchor: anchor)
        }
        let settings = AppSettings.shared
        let theme = ThemeStore.shared
        let sidebarState = SettingsSidebarState()
        let window = AppPopupWindowChrome.makeSettingsWindow(
            title: NSLocalizedString("settings.title", comment: "Settings window title"),
            onToggleSidebar: sidebarState.toggle
        )
        let content = SettingsView(
            sidebarState: sidebarState,
            hasActiveLibrarySession: true,
            onRequestClose: { [weak window] in window?.performClose(nil) }
        )
        .environment(settings)
        .environment(appSession.uiState)
        .environment(library)
        .environment(player)
        .environment(playback)
        .environment(lyrics)
        .environment(ledMeter)
        .environment(caches)
        .environment(importEnrichment)
        .environment(skinManager)
        .environment(caches.coverDownloadService)
        .environment(caches.netEaseCoverService)
        .environmentObject(appSession)
        .environmentObject(theme)
        .environment(\.libraryPresentedAccentColor, theme.accentColor)
        .modelContainer(appSession.sharedModelContainer)
        .preferredColorScheme(settings.colorScheme)
        .motionEnvironment()
        let hostingView = NSHostingView(rootView: content)
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.identifier = SettingsWindowMarker.identifier
        window.appearance = NSApp.appearance
        window.delegate = self
        window.center()
        self.window = window
        libraryReleaseObservation = AppPopupWindowChrome.closeSettingsOnLibraryRelease(
            window, generation: appSession.activeLibraryBinding.$generation
        )
        isPresented = true
        AppPromptCoordinator.shared.setObstruction(.settingsSheet, active: true)
        show(window)
    }

    func dismissForLibraryRepair() {
        guard let window else { return }
        if window.attachedSheet != nil {
            closesAfterSheet = true
        } else {
            window.performClose(nil)
        }
    }

    private func show(_ window: NSWindow) {
        if let source = NSApp.keyWindow, source !== window {
            window.level = source.styleMask.contains(.fullScreen) ? .floating : .normal
        }
        (window.attachedSheet ?? window).makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.attachedSheet == nil
    }

    func windowDidEndSheet(_ notification: Notification) {
        guard closesAfterSheet, let parent = notification.object as? NSWindow, parent === window else { return }
        DispatchQueue.main.async { [weak self, weak parent] in
            guard let self, let parent, parent === self.window else { return }
            self.dismissForLibraryRepair()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow, closingWindow === window else { return }
        window = nil
        libraryReleaseObservation = nil
        closesAfterSheet = false
        isPresented = false
        destination = nil
        AppPromptCoordinator.shared.setObstruction(.settingsSheet, active: false)
    }
}
