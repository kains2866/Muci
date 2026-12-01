//
//  WhatsNewWindowManager.swift
//  myPlayer2
//
//  kmgccc_player - WhatsNew Window Manager
//  Manages a separate window for What's New announcements.
//  Completely independent from main window view hierarchy.
//

import AppKit
import Combine
import SwiftUI
import WhatsNewKit

/// Manages an independent window for displaying What's New announcements.
/// This ensures the What's New display does not affect the main window's view hierarchy.
@MainActor
final class WhatsNewWindowManager: NSObject, NSWindowDelegate, ObservableObject {

    static let shared = WhatsNewWindowManager()

    @Published private(set) var isPresented = false

    private var whatsNewWindow: NSPanel?

    private override init() {
        super.init()
    }

    /// Asks the prompt coordinator to show the welcome overview (first launch)
    /// or the release notes, when either has content this install has not seen.
    func requestPresentationIfNeeded(coordinator: AppPromptCoordinator = .shared) {
        guard !isPresented, WhatsNewConfig.shouldShowAnnouncement() else { return }
        let isWelcome = WhatsNewConfig.shouldShowWelcome
        coordinator.submit(AppPromptRequest(
            id: .whatsNew,
            tier: isWelcome ? .blocking : .release
        ) { [weak self] in
            guard let self, !self.isPresented else { return false }
            self.show(whatsNew: isWelcome ? WhatsNewConfiguration.welcome : WhatsNewConfiguration.current)
            return true
        })
    }

    /// Show the What's New window with specific content.
    private func show(whatsNew: WhatsNew) {
        var whatsNew = whatsNew
        whatsNew.primaryAction.onDismiss = { [weak self] in
            Task { @MainActor [weak self] in
                self?.dismiss()
            }
        }

        let whatsNewView = WhatsNewView(whatsNew: whatsNew)

        let contentSize = NSSize(width: 520, height: 620)
        let (panel, surface) = AppDialogTokens.makePanel(title: "", contentSize: contentSize)

        panel.level = .floating
        panel.delegate = self

        let themedView = whatsNewView
            .appPopupSurface()
            .environment(AppSettings.shared)
            .environmentObject(ThemeStore.shared)
            .tint(ThemeStore.shared.accentColor)
            .accentColor(ThemeStore.shared.accentColor)
            .frame(width: contentSize.width, height: contentSize.height)
            .onExitCommand { [weak self] in self?.dismiss() }

        let hostingView = AppDialogTokens.makeHostingView(rootView: themedView)
        hostingView.frame = surface.bounds
        hostingView.autoresizingMask = [.width, .height]
        surface.addSubview(hostingView)

        applyCurrentAppearance(to: panel)

        whatsNewWindow = panel
        isPresented = true

        AppDialogTokens.presentWithMotion(panel)
    }

    /// Apply the current app appearance to the window.
    private func applyCurrentAppearance(to window: NSWindow) {
        let settings = AppSettings.shared
        if settings.followSystemAppearance {
            window.appearance = nil  // Follow system
        } else {
            let appearanceName: NSAppearance.Name = settings.manualAppearance == .dark
                ? .darkAqua
                : .aqua
            window.appearance = NSAppearance(named: appearanceName)
        }
    }

    /// Dismiss the What's New window.
    func dismiss() {
        guard let window = whatsNewWindow else { return }
        AppDialogTokens.animatePanelOpacity(window, to: 0) { [weak self] in
            guard self?.whatsNewWindow === window else { return }
            window.close()
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        WhatsNewConfig.markAsSeen()
        whatsNewWindow = nil
        isPresented = false
        AppPromptCoordinator.shared.finish(.whatsNew)
    }
}
