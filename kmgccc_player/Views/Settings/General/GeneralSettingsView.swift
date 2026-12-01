//
//  GeneralSettingsView.swift
//  myPlayer2
//
//  kmgccc_player - General Settings View
//

import SwiftUI

/// General settings: system integration and updates.
struct GeneralSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @AppStorage(UpdatePreferences.automaticUpdatesEnabledKey) private var automaticUpdatesEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsHeaderLabel("通用", systemImage: "gearshape")

            SettingsSection("常规") {
                HStack(alignment: .top, spacing: 14) {
                    SettingsSwitchRow(
                        title: "托盘播放进度",
                        isOn: Binding(
                            get: { settings.dockProgressVisible },
                            set: { settings.dockProgressVisible = $0 }
                        )
                    )
                    .frame(maxWidth: .infinity)

                    Divider()
                        .frame(height: 18)
                        .padding(.top, 2)

                    if UpdateCoordinator.shared.isUpdateFeedConfigured {
                        SettingsSwitchRow(
                            title: "自动更新",
                            isOn: $automaticUpdatesEnabled,
                            info: "自动检查并在后台下载更新；退出 App 或点击侧边栏“重启更新”时安装。"
                        )
                        .frame(maxWidth: .infinity)
                    } else {
                        Link("update.fork_releases", destination: ForkProjectLinks.releases)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .settingsSearchAnchor("general.main")
        }
        .onChange(of: automaticUpdatesEnabled) { _, enabled in
            UpdateCoordinator.shared.setAutomaticUpdatesEnabled(enabled)
        }
    }

}
