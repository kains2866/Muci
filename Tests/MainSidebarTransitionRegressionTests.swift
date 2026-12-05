import AppKit
import Darwin

@main
struct MainSidebarTransitionRegressionTests {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let layout = HomeWindowLayoutState.shared
        var failures: [String] = []

        for (windowWidth, inspectorWidth) in [(980.0, 0.0), (1080, 280), (1440, 280), (1600, 0)] {
            let size = CGSize(width: windowWidth, height: 600)
            let rightEdge = windowWidth - inspectorWidth
            let sidebarWidth = Constants.Layout.sidebarDefaultWidth
            let leftEdges: [CGFloat] = [186, 121, 48, 0, 48, 121, 186, sidebarWidth]
            layout.setGeometry(
                windowSize: size,
                centerRect: CGRect(x: sidebarWidth, y: 0, width: rightEdge - sidebarWidth, height: size.height),
                commitDiscreteImmediately: true
            )
            let tier = layout.discreteSnapshot.mode

            for edge in leftEdges {
                layout.setGeometry(
                    windowSize: size,
                    centerRect: CGRect(x: edge, y: 0, width: rightEdge - edge, height: size.height),
                    commitDiscreteImmediately: true
                )
                let snapshot = layout.discreteSnapshot
                if abs(CGFloat(snapshot.leftInset) - edge) > 0.75
                    || abs(CGFloat(snapshot.rightInset) - inspectorWidth) > 0.75 {
                    failures.append("Home inset drift at width \(windowWidth), divider \(edge)")
                }
                if abs(snapshot.contentWidth - (rightEdge - edge)) > 1.5 {
                    failures.append("Home content width drift at width \(windowWidth), divider \(edge)")
                }
                if snapshot.mode != tier {
                    failures.append("Home changed card sizes at width \(windowWidth), divider \(edge)")
                }
            }
        }

        for sidebarWidth in [CGFloat(0), Constants.Layout.sidebarDefaultWidth] {
            let size = CGSize(width: 1440, height: 600)
            layout.setGeometry(
                windowSize: size,
                centerRect: CGRect(x: sidebarWidth, y: 0, width: size.width - sidebarWidth, height: size.height),
                commitDiscreteImmediately: true
            )
            let modeBeforeToggle = layout.discreteSnapshot.mode
            let lyricsWidths: [CGFloat] = [48, 121, 186, 280]
            for lyricsWidth in lyricsWidths {
                let centerWidth = size.width - sidebarWidth - lyricsWidth
                layout.setGeometry(
                    windowSize: size,
                    centerRect: CGRect(x: sidebarWidth, y: 0, width: centerWidth, height: size.height),
                    commitDiscreteImmediately: true,
                    preserveLayoutMode: true
                )
                let snapshot = layout.discreteSnapshot
                if snapshot.mode != modeBeforeToggle {
                    failures.append("Home changed card sizes during the lyrics transition")
                }
                if abs(CGFloat(snapshot.leftInset) - sidebarWidth) > 0.75
                    || abs(CGFloat(snapshot.rightInset) - lyricsWidth) > 0.75
                    || abs(snapshot.contentWidth - centerWidth) > 1.5 {
                    failures.append("Home inset drift at lyrics width \(lyricsWidth), sidebar width \(sidebarWidth)")
                }
            }
            layout.commitDiscreteSnapshotImmediately()
            if layout.discreteSnapshot.mode == modeBeforeToggle {
                failures.append("Home did not update card sizes after the lyrics transition")
            }
        }

        let settled = layout.discreteSnapshot
        let size = CGSize(width: 1250, height: 600)
        let intermediate = CGRect(x: 180, y: 0, width: 1070, height: 600)
        let final = CGRect(x: 0, y: 0, width: 1250, height: 600)
        layout.setGeometry(windowSize: size, centerRect: intermediate)
        if layout.discreteSnapshot != settled {
            failures.append("Ordinary resize bypassed the existing Home debounce")
        }
        layout.setGeometry(windowSize: size, centerRect: final, commitDiscreteImmediately: true)
        let committed = layout.discreteSnapshot
        if committed.leftInset != 0 {
            failures.append("Immediate sidebar layout did not reach the final divider")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        if layout.discreteSnapshot != committed {
            failures.append("A pending resize changed the Home layout after the sidebar finished")
        }

        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("sidebar-toggle-test"))
        item.label = "Sidebar"
        item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: item.label)
        let originalImage = item.image
        AppKitMainToolbarPresentation.syncSidebarToggle(item: item, isSidebarVisible: false)
        let collapsedToolTip = item.toolTip
        AppKitMainToolbarPresentation.syncSidebarToggle(item: item, isSidebarVisible: true)
        if originalImage == nil || item.image !== originalImage {
            failures.append("Sidebar visibility replaced the toolbar toggle image")
        }
        if collapsedToolTip == nil || item.toolTip == nil || collapsedToolTip == item.toolTip {
            failures.append("Sidebar visibility did not update the toolbar toggle tooltip")
        }

        guard failures.isEmpty else {
            failures.forEach { print("FAIL: \($0)") }
            exit(EXIT_FAILURE)
        }
        print("PASS: Home sidebar geometry, sizing tiers, pending resize, and toolbar presentation")
    }
}

@MainActor
final class HomeArtworkPreheater {
    static let shared = HomeArtworkPreheater()
    func cancel() {}
}
