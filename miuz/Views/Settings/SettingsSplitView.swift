import MotionKit
import SwiftUI

@MainActor
@Observable
final class SettingsSidebarState {
    var visibility: NavigationSplitViewVisibility = .all

    func toggle() {
        visibility = visibility == .detailOnly ? .all : .detailOnly
    }
}

struct SettingsSplitView<Sidebar: View, Detail: View>: View {
    @Environment(\.motionPolicy) private var motionPolicy
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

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
        .motionAnimation(
            .layout,
            value: sidebarState.visibility,
            enabled: motionPolicy.resolving(accessibilityReduceMotion: accessibilityReduceMotion) == .full
        )
    }
}
