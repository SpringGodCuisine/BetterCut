import AppKit
import SwiftUI
import UniformTypeIdentifiers


// Select the property-wrapper version on SDKs that also declare a State macro.
private typealias ViewState<Value> = SwiftUI.State<Value>
extension Color {
    static let lagoon = Color(red:0.008,green:0.50,blue:0.46)
    static let jade = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        ? NSColor(srgbRed:0.32,green:0.88,blue:0.79,alpha:1)
        : NSColor(srgbRed:0.005,green:0.42,blue:0.39,alpha:1)
    })
}

enum CutAction: String, CaseIterable {
    case copy = "复制", edit = "标注", pin = "贴图", text = "提取文字", save = "保存"
    var symbol: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .edit: return "pencil.tip.crop.circle"
        case .pin: return "pin"
        case .text: return "text.viewfinder"
        case .save: return "square.and.arrow.down"
        }
    }
    var hint: String {
        switch self {
        case .copy: return "复制图片到剪贴板"
        case .edit: return "在标注窗口中编辑"
        case .pin: return "悬浮在其他窗口上方，双击关闭"
        case .text: return "在本机识别并复制文字"
        case .save: return "保存 PNG 到指定文件夹"
        }
    }
}

struct Highlight: ButtonStyle {
    var radius: CGFloat = 8
    var filled = false
    @ViewState private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.13 : (hover ? 0.065 : 0)),in:RoundedRectangle(cornerRadius:radius))
            .foregroundStyle(filled ? Color.white : (hover ? Color.jade : Color.primary))
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration:0.10),value:configuration.isPressed)
            .onHover { hover = $0 }
    }
}

struct GlyphButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:14,weight:.medium))
                .frame(width:28,height:28)
        }.buttonStyle(Highlight()).help(label).accessibilityLabel(label)
    }
}

struct ToolsRow: View {
    let compact: Bool
    let action: (CutAction) -> Void
    var body: some View {
        HStack(spacing:1) {
            ForEach(CutAction.allCases,id:\.self) { item in
                Button { action(item) } label: {
                    VStack(spacing:compact ? 3 : 5) {
                        Image(systemName:item.symbol).font(.system(size: compact ? 15 : 17,weight:.medium))
                            .frame(height:compact ? 17 : 20)
                        Text(item.rawValue).font(.system(size:compact ? 11 : 12,weight:.medium)).lineLimit(1)
                    }.frame(maxWidth:.infinity).frame(height:compact ? 42 : 51)
                }.buttonStyle(Highlight()).help(item.hint)
            }
        }
    }
}

struct ShotView: View {
    let shot: Shot
    var height: CGFloat
    let onOpen: () -> Void
    var body: some View {
        Image(decorative:shot.preview,scale:1)
            .resizable().interpolation(.high).scaledToFit()
            .frame(maxWidth:.infinity).frame(height:height)
            .background(.primary.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius:10))
            .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(.primary.opacity(0.085)) }
            .contentShape(Rectangle())
            .onTapGesture(perform:onOpen)
            .onDrag {
                let provider = NSItemProvider()
                provider.suggestedName = "Better Cut.png"
                provider.registerDataRepresentation(forTypeIdentifier:UTType.png.identifier,visibility:.all) { send in
                    send(shot.png,nil)
                    return nil
                }
                return provider
            }.help("\(shot.dimensions) 像素 · 点按标注，拖动分享")
            .accessibilityLabel("图片预览，点按标注").accessibilityAddTraits(.isButton).accessibilityAction { onOpen() }
    }
}

struct CaptureTile: View {
    let command: CutCommand
    let shortcut: String
    let conflict: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let primary = command == .region
        Button(action:action) {
            VStack(spacing:5) {
                Image(systemName:command.symbol).font(.system(size:22, weight:.medium))
                    .foregroundStyle(primary ? Color.white : Color.jade)
                    .frame(height:26)
                Text(command.title).font(.system(size:13,weight:.semibold))
                Text(conflict ? "快捷键冲突" : shortcut)
                    .font(.system(size:12,weight:.medium,design:.rounded)).tracking(0.6)
                    .foregroundStyle(primary ? Color.white.opacity(0.92) : Color.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth:.infinity).frame(height:91)
            .background {
                let shape = RoundedRectangle(cornerRadius:13)
                if primary {
                    shape.fill(LinearGradient(colors:[Color(red:0.01,green:0.62,blue:0.55),.lagoon],startPoint:.topLeading,endPoint:.bottomTrailing))
                        .shadow(color:.lagoon.opacity(0.13),radius:4,y:2)
                } else {
                    shape.fill(.white.opacity(scheme == .light ? 0.70 : 0.075))
                }
                shape.strokeBorder(.primary.opacity(0.09))
            }
        }
        .buttonStyle(Highlight(radius:13,filled:primary))
        .help(command == .screen ? "截取主显示器的完整画面" : command == .region ? "拖动选择范围，按空格切换到窗口" : "点选要截取的窗口")
    }
}

@MainActor struct Dashboard: View {
    @ObservedObject var studio: Studio
    @ObservedObject var keys: HotKeys
    @ObservedObject var prefs: Preferences
    @Environment(\.colorScheme) private var scheme
    @ViewState private var isTargeted = false
    private var current: Shot { studio.recent.current ?? studio.example }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:4) {
                Image(nsImage:studio.logo).resizable().frame(width:33,height:33).padding(.leading,-3)
                Text("Better Cut").font(.system(size:18,weight:.bold,design:.rounded))
                Spacer()
                timer
                GlyphButton(symbol:"gearshape",label:"设置") { studio.openSettings() }
                GlyphButton(symbol:"power",label:"退出 Better Cut") { NSApp.terminate(nil) }
            }.padding(.bottom,13)

            HStack(spacing:9) {
                ForEach(CutCommand.screenshots,id:\.self) { command in
                    CaptureTile(command:command,shortcut:keys.label(for:command),conflict:keys.conflicts.contains(command)) {
                        studio.startCapture(command)
                    }
                }
            }.padding(.bottom,9)
            RecordingStrip(keys:keys) { studio.recordAction() }.padding(.bottom,10)

            HStack(spacing:6) {
                if let entry = studio.recent.current {
                    let list = studio.recent.shots
                    let index = list.firstIndex(where:{ $0.id == entry.id }) ?? 0
                    Text("最近截屏").font(.system(size:13,weight:.semibold))
                    if list.count > 1 {
                        HStack(spacing:1) {
                            move("chevron.left","上一张",to:(index-1+list.count)%list.count)
                            Text("\(index+1) / \(list.count)").font(.system(size:11,weight:.medium)).monospacedDigit().foregroundStyle(.secondary)
                            move("chevron.right","下一张",to:(index+1)%list.count)
                        }
                    }
                } else {
                    Text("示例图片").font(.system(size:13,weight:.semibold))
                    Text("试试下方工具").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { studio.importFile() } label:{
                    Label("导入",systemImage:"photo.badge.plus").labelStyle(.titleAndIcon)
                        .font(.system(size:12,weight:.medium)).foregroundStyle(Color.jade).padding(.horizontal,5).frame(height:26)
                }.buttonStyle(Highlight()).help("打开本地图片")
                Menu {
                    Button("粘贴图片",systemImage:"doc.on.clipboard") { studio.pasteImage() }
                    Button("打开保存文件夹",systemImage:"folder") { studio.openFolder() }
                    if let item = studio.recent.current {
                        Divider()
                        Button("移除此图",systemImage:"minus.circle") { studio.recent.remove(item) }
                        Button("清空最近截屏",systemImage:"trash",role:.destructive) { studio.clearRecent() }
                    }
                } label: {
                    Image(systemName:"ellipsis.circle").font(.system(size:15)).frame(width:23,height:26)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作").accessibilityLabel("更多操作")
            }.frame(height:28).padding(.bottom,7)

            ShotView(shot:current,height:studio.shotHeight) { studio.run(.edit,with:current) }
                .contextMenu {
                    ForEach(CutAction.allCases, id:\.self) { item in
                        Button(item.rawValue, systemImage:item.symbol) { studio.run(item,with:current) }
                    }
                }

            ToolsRow(compact:false) { studio.run($0,with:current) }.padding(.vertical,9)
            DisplayStrip(control:studio.displays) { studio.openDisplays() }
                .padding(.bottom,10)
            Divider()
            footer.frame(height:38)
        }
        .padding(.horizontal,17).padding(.top,14)
        .frame(width:364)
        .background(scheme == .light ? Color.white.opacity(0.42) : Color.black.opacity(0.06))
        .tint(.jade)
        .onDrop(of:[UTType.image],isTargeted:$isTargeted) { items in
            guard let provider = items.first else { return false }
            studio.drop(provider)
            return true
        }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius:13).fill(Color.lagoon.opacity(0.10))
                    .strokeBorder(Color.jade, style:StrokeStyle(lineWidth:2,dash:[6,4])).padding(6).allowsHitTesting(false)
            }
        }
    }

    private func move(_ glyph: String, _ title:String, to index: Int) -> some View {
        Button {
            let shots = studio.recent.shots
            if shots.indices.contains(index) { studio.recent.select(shots[index]) }
        } label: {
            Image(systemName:glyph).font(.system(size:11,weight:.semibold)).frame(width:21,height:22)
        }.buttonStyle(Highlight()).accessibilityLabel(title)
    }

    private var timer: some View {
        Menu {
            Picker("下次截屏延时",selection:$studio.delay) {
                Text("立即截屏").tag(0)
                ForEach([3,5,10],id:\.self) { n in Text("\(n) 秒后").tag(n) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing:4) {
                Image(systemName:"timer").font(.system(size:15))
                if studio.delay > 0 { Text("\(studio.delay) 秒").font(.system(size:12,weight:.medium)) }
            }.foregroundStyle(studio.delay > 0 ? Color.jade : Color.primary).frame(minWidth:26,minHeight:28)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("下次截屏延时").accessibilityLabel("下次截屏延时")
    }

    private var footer: some View {
        HStack(spacing:6) {
            if let feedback = studio.feedback {
                Image(systemName:feedback.symbol).foregroundStyle(Color.jade)
                Text(feedback.message).lineLimit(1)
                Spacer()
                if let url = feedback.file {
                    Button("显示文件") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.plain).foregroundStyle(Color.jade)
                }
            } else if !keys.conflicts.isEmpty {
                Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)
                Text("快捷键已被占用").foregroundStyle(.secondary)
                Spacer()
                Button("更改快捷键") { studio.openSettings() }.buttonStyle(.plain).foregroundStyle(Color.jade)
            } else if studio.checkingAccess {
                Text("正在检查录屏权限…").foregroundStyle(.secondary)
                Spacer()
            } else if !studio.permitted {
                Image(systemName:"lock").foregroundStyle(.secondary)
                Text("截屏和录屏需要授权").foregroundStyle(.secondary)
                Spacer()
                Button("设置权限") { studio.authorize() }.buttonStyle(.plain).foregroundStyle(Color.jade)
            } else {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.jade)
                Text(prefs.summary).foregroundStyle(.secondary)
                Spacer()
                Button { studio.openFolder() } label: {
                    Label(prefs.folderName,systemImage:"folder").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).foregroundStyle(Color.jade).help(prefs.folder.path)
            }
        }.font(.system(size:12))
    }
}

@MainActor struct SettingsPane: View {
    @ObservedObject var studio: Studio
    @ObservedObject var keys: HotKeys
    @ObservedObject var prefs: Preferences
    var body: some View {
        Form {
            Section {
                ForEach(CutCommand.allCases,id:\.self) { cmd in
                    LabeledContent {
                        ShortcutRecorder(command:cmd,hotKeys:keys).frame(width:120,height:28)
                    } label:{
                        Label(cmd.title,systemImage:cmd.symbol)
                    }
                }
                HStack {
                    if keys.conflicts.isEmpty {
                        Text("点按后录入组合键。Delete 清除，Esc 取消。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("请更换已被占用的快捷键。").font(.caption).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("恢复默认") { keys.reset() }.controlSize(.small)
                }
            } header: { Text("全局快捷键") }
            Section {
                Toggle("自动复制到剪贴板",isOn:$prefs.autoCopy)
                Toggle("自动保存 PNG",isOn:$prefs.autoSave)
                LabeledContent("保存位置") {
                    Text(prefs.folderLabel)
                        .lineLimit(1).truncationMode(.middle).help(prefs.defaultFolder ? "桌面按种类叠放时，截屏会归入「截屏」叠放。" : prefs.folder.path)
                    if !prefs.defaultFolder {
                        Button("恢复默认") { prefs.folder = SaveLocation.desktop }.help("恢复到桌面")
                    }
                    Button("更改…") { prefs.chooseFolder() }
                }
                Toggle("在屏幕右下角显示预览",isOn:$prefs.showPreview)
                    .disabled(!prefs.autoSave && !prefs.autoCopy && !prefs.keepRecent)
                Toggle("在内存中保留最近 6 张",isOn:$prefs.keepRecent)
                Toggle("保留窗口阴影",isOn:$prefs.showShadows)
            } header: { Text("截屏与保存") } footer: {
                Text("退出时清空最近截屏。录屏自动保存为 MP4，和截屏共用保存位置。")
            }
            Section {
                LoginItemRow(login:studio.login)
                LabeledContent {
                    if studio.checkingAccess {
                        Text("正在检查…").foregroundStyle(.secondary)
                    } else if studio.permitted {
                        HStack(spacing:10) {
                            Label(studio.verifiedByKit ? "已验证" : "已允许",systemImage:"checkmark.circle.fill").foregroundStyle(Color.jade)
                            Button("重新检查") { studio.authorize() }.controlSize(.small).help("通过录屏服务检查权限，不截取画面")
                        }
                    } else {
                        Button("设置权限…") { studio.authorize() }
                    }
                } label: {
                    Label("录屏权限",systemImage:"lock.shield")
                }
            } footer: {
                Text("仅在你主动截屏或录屏时获取画面。录屏声音默认关闭，文字识别在本机完成。")
            }
        }
        .formStyle(.grouped).toggleStyle(.switch).tint(.lagoon)
        .frame(width:462,height: min(700,(NSScreen.main?.visibleFrame.height ?? 750) - 52))
        .onChange(of:prefs.keepRecent) { _, keep in if !keep { studio.clearRecent() } }
        .onChange(of:prefs.keepRecent || prefs.autoCopy || prefs.autoSave) { _, hasOutput in
            if !hasOutput { prefs.showPreview = true }
        }
    }
}
