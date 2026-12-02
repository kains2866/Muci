import Combine
import MotionKit
import SwiftUI

extension EnvironmentValues {
    @Entry var batchTrackEditorLibraryGeneration: Published<UInt64>.Publisher? = nil
}

extension View {
    func batchTrackEditorWindow<Request: Identifiable, Editor: View>(
        item: Binding<Request?>,
        onDismiss: @escaping () -> Void = {},
        @ViewBuilder editor: @escaping (Request, @escaping () -> Void) -> Editor
    ) -> some View where Request.ID == UUID {
        modifier(BatchTrackEditorWindowModifier(item: item, onDismiss: onDismiss, editor: editor))
    }
}

private struct BatchTrackEditorWindowModifier<Request: Identifiable, Editor: View>: ViewModifier where Request.ID == UUID {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryViewModel.self) private var libraryVM
    @Environment(PlayerViewModel.self) private var playerVM
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(LyricsViewModel.self) private var lyricsVM
    @Environment(LibraryCacheServices.self) private var caches
    @Environment(ImportEnrichmentService.self) private var enrichment
    @Environment(UIStateViewModel.self) private var uiState
    @Environment(\.motionTokens) private var motionTokens
    @Environment(\.motionPolicy) private var motionPolicy
    @Environment(\.batchTrackEditorLibraryGeneration) private var libraryGeneration
    @EnvironmentObject private var theme: ThemeStore
    @Binding var item: Request?
    let onDismiss: () -> Void
    let editor: (Request, @escaping () -> Void) -> Editor

    private let presenter = BatchTrackEditWindowPresenter.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: item?.id, initial: true) { _, _ in
                if let item { show(item) }
            }
    }

    private func show(_ request: Request) {
        presenter.present(requestID: request.id, libraryGeneration: libraryGeneration, onClose: {
            item = nil
            onDismiss()
        }) { requestClose in
            editor(request, requestClose)
                .environment(settings)
                .environment(libraryVM)
                .environment(playerVM)
                .environment(playback)
                .environment(lyricsVM)
                .environment(caches)
                .environment(enrichment)
                .environment(uiState)
                .environment(caches.coverDownloadService)
                .environment(caches.netEaseCoverService)
                .environmentObject(theme)
                .preferredColorScheme(settings.colorScheme)
                .motionEnvironment(tokens: motionTokens, policy: motionPolicy)
        }
        if presenter.requestID != request.id { item = nil }
    }
}
