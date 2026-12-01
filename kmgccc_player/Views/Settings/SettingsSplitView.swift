import AppKit
import SwiftUI

@MainActor
@Observable
final class SettingsSidebarState {
    var visibility: NavigationSplitViewVisibility = .all

    func toggle() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var transaction = Transaction(animation: reduceMotion ? nil : .default)
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) {
            visibility = visibility == .detailOnly ? .all : .detailOnly
        }
    }
}

struct SettingsSplitView<Sidebar: View, Detail: View>: View {
    @Bindable var sidebarState: SettingsSidebarState
    let sidebarWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat)
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebarState.visibility) {
            sidebar()
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: sidebarWidth.min, ideal: sidebarWidth.ideal, max: sidebarWidth.max)
        } detail: {
            detail()
                .toolbar(removing: .sidebarToggle)
        }
        .navigationSplitViewStyle(.prominentDetail)
    }
}
