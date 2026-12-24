import SwiftUI
import AppKit

private extension Color {
    static let movieRed = Color(red:0.82,green:0.17,blue:0.23)
    static let movieAccent = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        ? NSColor(srgbRed:1,green:0.45,blue:0.46,alpha:1)
        : NSColor(srgbRed:0.81,green:0.14,blue:0.21,alpha:1)
    })
}

@MainActor struct RecordingStrip: View {
    @ObservedObject var keys: HotKeys
    let open: () -> Void
    var body: some View {
        Button(action:open) {
            HStack(spacing:8) {
                Image(systemName:"record.circle").font(.system(size:17,weight:.semibold)).foregroundStyle(Color.movieAccent)
                Text("录屏").font(.system(size:13,weight:.semibold))
                Text("区域、窗口或全屏").font(.system(size:12)).foregroundStyle(.secondary)
                Spacer(minLength:2)
                Text(keys.conflicts.contains(.record) ? "快捷键冲突" : keys.label(for:.record))
                    .font(.system(size:12,weight:.medium,design:.rounded)).tracking(0.6)
                    .lineLimit(1).minimumScaleFactor(0.76).foregroundStyle(.secondary)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal,10).frame(height:36)
            .background(Color.movieAccent.opacity(0.065),in:RoundedRectangle(cornerRadius:10))
        }
        .buttonStyle(Highlight(radius:10))
        .accessibilityLabel("录屏")
        .help("打开录屏面板，录制时再次按快捷键停止并保存")
    }
}

enum RecordingLayout {
    static let width: CGFloat = 438
    static func height(hasMovie: Bool) -> CGFloat {
        var height: CGFloat = 476
        if #unavailable(macOS 15.0) { height -= 40 }
        return height + (hasMovie ? 64 : 0)
    }
    static func fittingHeight(hasMovie: Bool, visibleHeight: CGFloat) -> CGFloat {
        max(296,min(height(hasMovie:hasMovie),floor(visibleHeight)-62))
    }
}

@MainActor struct RecordingPane: View {
    @ObservedObject var control: RecordingControl
    @ObservedObject var prefs: Preferences
    @ObservedObject var keys: HotKeys
    @Environment(\.colorScheme) private var scheme
    private var choice: RecordingArea { control.options.area }

    private var details: some View {
        VStack(spacing:13) {
            videoOptions
            toggles
            destination
            if let result = control.last, let file = result.primary {
                recent(result,file:file)
            }
        }
    }

    var body: some View {
        VStack(spacing:14) {
            source.fixedSize(horizontal:false,vertical:true)
            if control.paneHeight < RecordingLayout.height(hasMovie:control.last?.primary != nil) {
                ScrollView {
                    details.fixedSize(horizontal:false,vertical:true).padding(.trailing,8)
                }
            } else {
                details.fixedSize(horizontal:false,vertical:true)
                    .frame(maxHeight:.infinity,alignment:.center)
            }
            VStack(spacing:10) {
                Button { control.begin() } label: {
                    Label(control.busy ? "正在准备…" : choice.startTitle,systemImage:"record.circle")
                        .foregroundStyle(.white)
                        .font(.system(size:15,weight:.semibold)).frame(maxWidth:.infinity).frame(height:42)
                        .background(Color.movieRed,in:RoundedRectangle(cornerRadius:11))
                }.buttonStyle(Highlight(radius:11,filled:true)).keyboardShortcut(.defaultAction)
                    .disabled(choice == .screen && control.screens.isEmpty)
                let shortcut = keys.label(for:.record)
                let hasKey = !keys.conflicts.contains(.record) && shortcut != "未设置"
                Text(hasKey ? "按 \(shortcut) 或点菜单栏停止，右键暂停或继续" : "点菜单栏停止，右键暂停或继续")
                    .font(.system(size:12)).foregroundStyle(.secondary)
            }
        }
        .disabled(control.busy)
        .padding(.horizontal,20).padding(.top,10).padding(.bottom,17)
        .frame(width:RecordingLayout.width,height:control.paneHeight)
        .tint(.lagoon)
    }

    private var source: some View {
        VStack(spacing:7) {
            HStack(spacing:9) {
                ForEach(RecordingArea.allCases,id:\.self) { area in
                    let picked = area == choice
                    Button { control.options.area = area } label: {
                        VStack(spacing:6) {
                            Image(systemName:area.symbol).font(.system(size:22,weight:.medium)).frame(height:25)
                            Text(area.title).font(.system(size:13,weight:.semibold))
                        }
                        .frame(maxWidth:.infinity).frame(height:74)
                        .foregroundStyle(picked ? Color.jade : Color.primary)
                        .background(picked ? Color.jade.opacity(0.09) : cardColor,in:RoundedRectangle(cornerRadius:12))
                        .overlay {
                            RoundedRectangle(cornerRadius:12).strokeBorder(picked ? Color.jade.opacity(0.86) : Color.primary.opacity(0.08),
                                                                          lineWidth:picked ? 1.5 : 1)
                        }
                        .overlay(alignment:.topTrailing) {
                            if picked {
                                Image(systemName:"checkmark.circle.fill").font(.system(size:13)).foregroundStyle(Color.jade).padding(7)
                            }
                        }
                    }.buttonStyle(Highlight(radius:12))
                        .accessibilityLabel(area.title).accessibilityAddTraits(picked ? .isSelected : [])
                }
            }
            Group {
                switch choice {
                case .region:
                    Text("拖动选区，松开后准备录制。按 Esc 取消。")
                case .window:
                    Text("点选一个窗口，移动时录制画面会跟随。")
                case .screen:
                    HStack(spacing:6) {
                        Image(systemName:"display")
                        Picker("录制屏幕",selection:$control.displayID) {
                            ForEach(Array(control.screens.enumerated()),id:\.element.id) { index,screen in
                                let size = try? control.options.quality.pixels(for:screen.points,scale:screen.scale)
                                let output = size.map { " · \(Int($0.width)) × \(Int($0.height))" } ?? ""
                                Text("\(index + 1). \(screen.name)\(output)").tag(screen.id)
                            }
                        }.labelsHidden().fixedSize(horizontal:false,vertical:true)
                    }.padding(.horizontal,30)
                }
            }.font(.system(size:12)).foregroundStyle(.secondary).frame(height:26)
        }
    }

    private var cardColor: Color { Color.white.opacity(scheme == .light ? 0.73 : 0.068) }

    private var videoOptions: some View {
        VStack(spacing:9) {
            HStack {
                Label("画质",systemImage:"sparkles.tv")
                Spacer()
                Picker("画质",selection:$control.options.quality) {
                    ForEach(RecordingOptions.Quality.allCases,id:\.self) { level in Text(level.rawValue).tag(level) }
                }.labelsHidden().pickerStyle(.segmented)
                    .help("按原始比例录制，不放大画面。原始清晰度最高 4096 × 2304，轻量模式最高 1920 × 1080。")
            }
            Divider()
            HStack(spacing:6) {
                Label("帧率",systemImage:"speedometer").fixedSize()
                Picker("帧率上限",selection:$control.options.fps) {
                    Text("30 帧").tag(30)
                    Text("60 帧").tag(60)
                }.labelsHidden().pickerStyle(.segmented).frame(width:126)
                    .help("每秒最多录制 30 或 60 帧")
                Spacer(minLength:4)
                Label("倒计时",systemImage:"timer").fixedSize()
                Picker("倒计时",selection:$control.options.delay) {
                    Text("无").tag(0)
                    Text("3 秒").tag(3)
                    Text("5 秒").tag(5)
                }.labelsHidden().frame(width:74)
            }
        }
        .padding(13)
        .background(cardColor,in:RoundedRectangle(cornerRadius:12))
    }

    private var toggles: some View {
        VStack(spacing:11) {
            HStack(spacing:18) {
                option("系统声音",icon:"speaker.wave.2",value:$control.sound.system)
                    .help("仅本次录制。录制选区时声音范围不受选区限制。")
                if #available(macOS 15.0, *) {
                    option("麦克风",icon:"mic",value:$control.sound.microphone)
                        .help("仅本次录制，使用 Mac 当前的默认麦克风")
                } else {
                    option("显示指针",icon:"cursorarrow",value:$control.options.cursor)
                }
            }
            if #available(macOS 15.0, *) {
                Divider()
                HStack(spacing:18) {
                    option("显示指针",icon:"cursorarrow",value:$control.options.cursor)
                    option("突出点按",icon:"cursorarrow.click",value:Binding(get:{
                        control.options.cursor && control.options.clicks
                    },set:{ control.options.clicks = $0 })).disabled(!control.options.cursor)
                }
            }
        }
        .padding(13)
        .background(cardColor,in:RoundedRectangle(cornerRadius:12))
    }

    private func option(_ title: String,icon: String,value: Binding<Bool>) -> some View {
        HStack(spacing:7) {
            Image(systemName:icon).frame(width:19).foregroundStyle(value.wrappedValue ? Color.jade : .secondary)
            Text(title).font(.system(size:13))
            Spacer(minLength:2)
            Toggle(title,isOn:value).toggleStyle(.switch).labelsHidden().controlSize(.small)
                .accessibilityLabel(title)
        }.frame(maxWidth:.infinity)
    }

    private var destination: some View {
        HStack(spacing:7) {
            Image(systemName:"folder").foregroundStyle(Color.jade)
            Text("MP4 保存到").foregroundStyle(.secondary)
            Text(prefs.defaultFolder ? "桌面 · 截屏叠放" : prefs.folderLabel)
                .lineLimit(1).truncationMode(.middle)
                .help(prefs.defaultFolder ? "按种类叠放时，访达按截屏标记归类。" : prefs.folder.path)
            Spacer(minLength:5)
            Button("更改…") { prefs.chooseFolder() }.controlSize(.small).help("更改录屏与截屏共用的保存位置")
        }.font(.system(size:12)).padding(.horizontal,3)
    }

    private func recent(_ item: RecordingResult,file: URL) -> some View {
        HStack(spacing:8) {
            Image(systemName:"film").font(.system(size:17)).foregroundStyle(Color.jade)
            VStack(alignment:.leading,spacing:2) {
                Text("上次录屏 · \(RecordingClock.label(item.duration))").font(.system(size:12,weight:.medium))
                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:4)
            if item.duration > 0 {
                GlyphButton(symbol:"play.circle",label:"播放上次录屏") { NSWorkspace.shared.open(file) }
            }
            GlyphButton(symbol:"folder",label:"在访达中显示上次录屏") {
                NSWorkspace.shared.activateFileViewerSelecting(item.files)
            }
        }.padding(.horizontal,12).padding(.vertical,9).background(Color.jade.opacity(0.06),in:RoundedRectangle(cornerRadius:11))
    }
}
