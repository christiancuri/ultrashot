import AnnotateKit
import AppKit

/// Live copy: while annotating, the edited selection goes on the clipboard by itself, so
/// ⌘V works without pressing Copy. Runs when ``AnnotationSession/onLiveExport`` is set.
extension AnnotationSession {
    /// What the last live export showed; an unchanged state is not exported again (tool or
    /// color picks call the editor's change handler too).
    struct LiveExportState: Equatable {
        let document: AnnotationDocument
        let selection: CGRect
    }

    /// Waits for edits and drags to pause, then exports once.
    static let liveExportDelay: Duration = .milliseconds(300)

    func scheduleLiveExport() {
        guard onLiveExport != nil else { return }
        liveExportTask?.cancel()
        liveExportTask = Task { [weak self] in
            try? await Task.sleep(for: Self.liveExportDelay)
            guard !Task.isCancelled else { return }
            self?.liveExport()
        }
    }

    private func liveExport() {
        guard let onLiveExport, let view = selectionView, view.mode == .adjust, let selection = view.selection else { return }
        let state = LiveExportState(document: editor.document, selection: selection)
        guard state != lastLiveExport, let image = exportImage(commitText: false) else { return }
        lastLiveExport = state
        onLiveExport(image)
        Log.annotate.info("live copy \(image.width)x\(image.height)")
    }
}
