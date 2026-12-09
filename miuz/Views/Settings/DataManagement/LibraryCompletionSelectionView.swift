import SwiftUI

struct LibraryCompletionSelectionView: View {
    let onStart: (LibraryCompletionOptions) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeStore: ThemeStore
    @State private var options = LibraryCompletionOptions()

    var body: some View {
        SettingsTaskDialog(
            title: "补全所有歌曲信息",
            subtitle: "后台补全当前资料库，可在侧栏查看进度。",
            systemImage: "wand.and.sparkles",
            iconColor: themeStore.accentColor,
            onClose: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsTaskOptionToggle(
                    title: "补全歌曲信息",
                    detail: "补全歌曲资料、封面、专辑和艺人信息。",
                    isOn: $options.fillMetadata
                )
                SettingsTaskOptionToggle(
                    title: "补全动态封面",
                    detail: "按专辑查找，同一专辑的歌曲共用一份。",
                    isOn: $options.fillMotionArtwork
                )
                SettingsTaskOptionToggle(
                    title: "补全歌词",
                    detail: "为没有歌词的歌曲查找并保存歌词。",
                    isOn: $options.fillLyrics
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } footer: {
            SettingsTaskDialogButton("取消", kind: .secondary) { dismiss() }
            SettingsTaskDialogButton("开始补全", kind: .primary, disabled: !options.hasSelection) {
                dismiss()
                onStart(options)
            }
        }
        .frame(width: 480)
    }
}
