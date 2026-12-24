import AppKit
import SwiftUI

struct Feedback {
    let message: String
    var symbol = "checkmark.circle.fill"
    var file: URL?
}

@MainActor struct PreviewCard: View {
    let shot: Shot?
    let feedback: Feedback
    let action: (CutAction) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing:6) {
            HStack(spacing:6) {
                Image(systemName:feedback.symbol).font(.system(size:14)).foregroundStyle(Color.jade)
                Text(feedback.message).font(.system(size:12,weight:.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:2)
                if let url = feedback.file {
                    if url.pathExtension.lowercased() == "mp4" {
                        Button {
                            NSWorkspace.shared.open(url)
                            close()
                        } label: {
                            Image(systemName:"play.circle").frame(width:22,height:22)
                        }.buttonStyle(Highlight()).help("播放录屏").accessibilityLabel("播放录屏")
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                        close()
                    } label: {
                        Image(systemName:"folder").frame(width:22,height:22)
                    }.buttonStyle(Highlight()).help("在访达中显示").accessibilityLabel("在访达中显示")
                }
                Button(action:close) {
                    Image(systemName:"xmark").font(.system(size:10,weight:.bold)).frame(width:21,height:21)
                }.buttonStyle(Highlight()).help("关闭预览").accessibilityLabel("关闭预览")
            }
            if let shot {
                ShotView(shot:shot,height:112) { action(.edit) }
                ToolsRow(compact:true,action:action)
            }
        }
        .frame(width:258)
        .padding(.horizontal,12).padding(.top,9).padding(.bottom,shot != nil ? 8 : 9)
        .background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:16))
        .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(Color.primary.opacity(0.12)) }
    }
}

private class QuietPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
}
private class QuickHost<Content:View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class Preview {
    private var panel: NSPanel?
    private var dismissal: Task<Void,Never>?
    func show(_ feedback: Feedback, shot: Shot? = nil, action: @escaping (CutAction)->Void = { _ in }) {
        hide()
        guard let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let card = PreviewCard(shot:shot,feedback:feedback,action:action) { [weak self] in self?.hide() }
        let host = QuickHost(rootView:card)
        let area = screen.visibleFrame
        let size = host.fittingSize
        let frame = CGRect(x:area.maxX - size.width - 18, y:area.minY + 18, width:size.width, height:size.height)
        let panel = QuietPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = "Better Cut 预览"
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient,.moveToActiveSpace,.fullScreenAuxiliary,.ignoresCycle]
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
        // No global event monitors. Pause dismissal as long as the pointer stays inside.
        dismissal = Task { [weak self, weak panel] in
            var ticks = shot == nil && feedback.file?.pathExtension != "mp4" ? 20 : 60
            while ticks > 0 {
                try? await Task.sleep(for:.milliseconds(100))
                guard !Task.isCancelled, let panel else { return }
                if panel.frame.contains(NSEvent.mouseLocation) { ticks = max(15,ticks) }
                else { ticks -= 1 }
            }
            self?.hide()
        }
    }
    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
