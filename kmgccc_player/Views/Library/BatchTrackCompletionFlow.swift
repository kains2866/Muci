import SwiftUI

struct BatchTrackCompletionFlow: View {
    @Environment(ImportEnrichmentService.self) private var enrichment
    @EnvironmentObject private var themeStore: ThemeStore

    let tracks: [Track]
    let onRequestClose: () -> Void

    @State private var options = LibraryCompletionOptions(fillMotionArtwork: false)
    @State private var eligibleTrackCount: Int?
    @State private var operationID: UUID?
    @State private var manualTracks: [Track]?
    @State private var reviewTrackIDs: Set<UUID>?
    @State private var startFailed = false

    private var trackIDs: Set<UUID> { Set(tracks.map(\.id)) }

    private var progress: SelectedTrackCompletionSnapshot? {
        guard let operationID, enrichment.selectedCompletion?.id == operationID else { return nil }
        return enrichment.selectedCompletion
    }

    var body: some View {
        Group {
            if let manualTracks {
                BatchTrackEditSheet(tracks: manualTracks, onRequestClose: onRequestClose)
            } else {
                completionView
            }
        }
        .onDisappear {
            if let operationID { enrichment.cancelSelectedCompletion(id: operationID) }
        }
        .task(id: reviewTrackIDs) {
            guard let reviewTrackIDs else { return }
            let refreshed = await enrichment.tracksForSelectedCompletionReview(trackIDs: reviewTrackIDs)
            guard !Task.isCancelled else { return }
            let byID = Dictionary(refreshed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let remaining = tracks.compactMap { byID[$0.id] }
            self.reviewTrackIDs = nil
            if remaining.isEmpty {
                onRequestClose()
            } else {
                manualTracks = remaining
            }
        }
    }

    private var completionView: some View {
        SettingsTaskDialog(
            title: String(localized: "batch_completion.title", defaultValue: "批量补全歌曲信息"),
            subtitle: String(localized: "batch_completion.selection", defaultValue: "已选 \(tracks.count) 首歌曲"),
            systemImage: "wand.and.sparkles",
            iconColor: themeStore.accentColor,
            onClose: onRequestClose
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let progress {
                    completionStatus(progress)
                } else {
                    completionOptions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } footer: {
            if let progress {
                completionActions(progress)
            } else {
                SettingsTaskDialogButton("手动编辑", kind: .secondary, disabled: reviewTrackIDs != nil) {
                    reviewTrackIDs = trackIDs
                }
                SettingsTaskDialogButton(
                    "开始补全", kind: .primary, disabled: (eligibleTrackCount ?? 0) == 0 || reviewTrackIDs != nil
                ) {
                    operationID = enrichment.startSelectedCompletion(trackIDs: trackIDs, options: options)
                    startFailed = operationID == nil
                }
            }
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: options) {
            eligibleTrackCount = nil
            let eligible = await enrichment.previewSelectedCompletion(trackIDs: trackIDs, options: options)
            guard !Task.isCancelled else { return }
            eligibleTrackCount = eligible.count
        }
    }

    private var completionOptions: some View {
        Group {
            SettingsTaskOptionToggle(
                title: String(localized: "batch_completion.metadata", defaultValue: "歌曲资料和封面"),
                detail: String(localized: "batch_completion.metadata_detail", defaultValue: "检查专辑、流派、语言、厂牌、发行日期和缺失封面。"),
                isOn: $options.fillMetadata
            )
            SettingsTaskOptionToggle(
                title: String(localized: "batch_completion.lyrics", defaultValue: "歌词"),
                detail: String(localized: "batch_completion.lyrics_detail", defaultValue: "为允许自动获取且没有歌词的歌曲查找歌词。"),
                isOn: $options.fillLyrics
            )
            if let eligibleTrackCount {
                Text(String(localized: "batch_completion.eligible", defaultValue: "\(eligibleTrackCount) 首歌曲有可补全的缺项。已手动编辑的字段会保留。"))
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            if startFailed {
                Text("已有补全任务在运行，请稍后重试。")
                    .settingsDescriptionStyle()
            }
        }
    }

    private func completionStatus(_ progress: SelectedTrackCompletionSnapshot) -> some View {
        Group {
            if progress.isRunning {
                ProgressView(value: Double(progress.completedCount), total: Double(max(1, progress.totalCount))) {
                    Text(String(localized: "batch_completion.progress", defaultValue: "已处理 \(progress.completedCount) / \(progress.totalCount) 首"))
                }
            } else {
                if progress.isCancelled {
                    Text("已停止补全，已保存的结果会保留。")
                }
                if !progress.isCancelled, progress.unresolvedTrackIDs.isEmpty {
                    Text("补全完成。")
                } else {
                    Text(String(localized: "batch_completion.unmatched", defaultValue: "未匹配 \(progress.unmatched.count) 首"))
                    Text(String(localized: "batch_completion.ambiguous", defaultValue: "匹配不确定 \(progress.ambiguous.count) 首"))
                    Text(String(localized: "batch_completion.failed", defaultValue: "查询失败 \(progress.failed.count) 首"))
                }
            }
        }
    }

    @ViewBuilder
    private func completionActions(_ progress: SelectedTrackCompletionSnapshot) -> some View {
        if progress.isRunning {
            SettingsTaskDialogButton("停止补全", kind: .secondary) {
                enrichment.cancelSelectedCompletion(id: progress.id)
            }
        } else {
            SettingsTaskDialogButton("完成", kind: .secondary, action: onRequestClose)
            if !progress.unresolvedTrackIDs.isEmpty {
                SettingsTaskDialogButton("复核剩余歌曲", kind: .primary, disabled: reviewTrackIDs != nil) {
                    reviewTrackIDs = progress.unresolvedTrackIDs
                }
            }
        }
    }

}
