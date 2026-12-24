import AppKit
import SwiftUI

/// A persistent entry in the capture popover. No settings change while browsing.
@MainActor struct DisplayStrip: View {
    @ObservedObject var control: DisplayControl
    let open: () -> Void

    var body: some View {
        Button(action:open) {
            HStack(spacing:8) {
                Image(systemName:"display").font(.system(size:15,weight:.medium)).foregroundStyle(Color.jade)
                Text("显示器").font(.system(size:12,weight:.semibold))
                Spacer(minLength:3)
                if let mode = control.selected?.current {
                    Text(mode.size.label + "  ·  " + mode.rateLabel).monospacedDigit()
                        .font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    if mode.isHiDPI {
                        Text("HiDPI").font(.system(size:10,weight:.bold,design:.rounded))
                            .foregroundStyle(Color.jade).padding(.horizontal,6).padding(.vertical,3)
                            .background(Color.jade.opacity(0.09),in:Capsule())
                    }
                }
                Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal,10).frame(height:35)
            .background(Color.jade.opacity(0.058),in:RoundedRectangle(cornerRadius:9))
        }
        .buttonStyle(Highlight(radius:9))
        .help("调整分辨率、刷新率和 HiDPI")
    }
}

private struct MonitorPicture: View {
    let mode: ScreenMode
    let image: CGImage

    var body: some View {
        let aspect = min(3.0,max(0.52,mode.size.aspect))
        let width = min(122,60 * aspect)
        let height = width/aspect
        VStack(spacing:0) {
            Image(decorative:image,scale:1).resizable().scaledToFill()
                .frame(width:width,height:height)
                .clipShape(RoundedRectangle(cornerRadius:3))
                .overlay { RoundedRectangle(cornerRadius:3).strokeBorder(Color.black.opacity(0.1)) }
                .padding(3).background(Color(white:0.13),in:RoundedRectangle(cornerRadius:5))
            Rectangle().fill(LinearGradient(colors:[.gray,Color(white:0.74)],startPoint:.top,endPoint:.bottom))
                .frame(width:17,height:9)
            Capsule().fill(LinearGradient(colors:[Color(white:0.73),.gray],startPoint:.top,endPoint:.bottom))
                .frame(width:38,height:3)
        }
        .shadow(color:.black.opacity(0.12),radius:4,y:3)
        .frame(width:130,height:78)
        .accessibilityHidden(true)
    }
}

@MainActor struct DisplayPane: View {
    @ObservedObject var control: DisplayControl
    let image: CGImage
    @Environment(\.colorScheme) private var scheme
    private var card: Color { .white.opacity(scheme == .dark ? 0.065 : 0.88) }
    private var selected: Color { Color.jade.opacity(scheme == .dark ? 0.15 : 0.08) }

    var body: some View {
        Group {
            if let screen = control.selected, let draft = control.draft {
                if control.confirming {
                    confirmation(screen,draft)
                } else {
                    configuration(screen,draft)
                }
            } else {
                VStack(spacing:16) {
                    Image(systemName:"display.trianglebadge.exclamationmark").font(.system(size:36))
                    Text("未检测到可调整的显示器").font(.headline)
                    Button("重新检测") { control.refresh() }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .tint(.lagoon)
        .frame(minWidth:438,minHeight:325)
        .background(Color(nsColor:.windowBackgroundColor))
    }

    private func configuration(_ screen: MonitorInfo, _ draft: ScreenMode) -> some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    header(screen)
                    if screen.mirrored {
                        Label("正在镜像显示。请先在系统设置里关闭镜像，再单独调整这台显示器。",systemImage:"rectangle.on.rectangle")
                            .foregroundStyle(.secondary).padding(.top,12)
                    } else {
                        let matched = screen.sizes(hiDPI:draft.isHiDPI).filter { $0.similar(to:screen.current.size) }
                        let presets = matched.count <= 10 ? matched : screen.presets(for:draft)
                        if presets.count > 1 {
                            scales(presets,chosen:draft.size)
                        }
                        options(screen,draft)
                        explanation(screen,draft)
                    }
                }.padding(.horizontal,22).padding(.top,10).padding(.bottom,12)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack(spacing:12) {
                if let text = control.message {
                    Image(systemName:control.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(control.warning ? Color.orange : Color.jade)
                    Text(text).font(.system(size:12)).lineLimit(2).help(text)
                } else if control.canApply {
                    Text("预览后 \(control.previewSeconds) 秒内未确认将自动还原").font(.system(size:12)).foregroundStyle(.secondary)
                } else {
                    Text("\(screen.choices.count) 个模式可用").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                if control.canApply {
                    Button("重置") { control.reset() }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("放弃本次选择，回到当前设置")
                }
                if !screen.mirrored {
                    Button("预览更改") { control.apply() }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(!control.canApply)
                }
            }.padding(.horizontal,22).frame(height:60)
        }
    }

    private func header(_ screen: MonitorInfo) -> some View {
        HStack(spacing:16) {
            MonitorPicture(mode:screen.current,image:image)
            VStack(alignment:.leading,spacing:6) {
                Text((screen.isMain ? "主显示器" : "扩展显示器") + "  ·  " + (screen.builtIn ? "内建" : "外接"))
                    .foregroundStyle(Color.jade).font(.system(size:11,weight:.semibold))
                if control.monitors.count > 1 {
                    Menu {
                        ForEach(control.monitors) { other in
                            Button { control.selectMonitor(other.id) } label:{
                                let name = other.name + (other.isMain ? "（主显示器）" : "")
                                if other.id == screen.id { Label(name,systemImage:"checkmark") } else { Text(name) }
                            }
                        }
                    } label:{
                        Text(screen.name).font(.system(size:20,weight:.bold,design:.rounded)).lineLimit(1)
                    }.menuStyle(.borderlessButton).fixedSize(horizontal:false,vertical:true)
                } else {
                    Text(screen.name).font(.system(size:21,weight:.bold,design:.rounded)).lineLimit(1)
                }
                Text("当前  " + screen.current.summary)
                    .font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.77)
            }.frame(maxWidth:.infinity,alignment:.leading)
            GlyphButton(symbol:"arrow.clockwise",label:"重新检测显示器") { control.refresh() }
        }
        .padding(.horizontal,12).padding(.vertical,13)
        .background(LinearGradient(colors:[Color.jade.opacity(0.105),Color.jade.opacity(0.028)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:15))
    }

    private func scales(_ sizes:[ScreenSize], chosen:ScreenSize) -> some View {
        VStack(spacing:7) {
            HStack {
                Text("更大字体")
                Spacer()
                Text("更多空间")
            }.font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
            let columns = sizes.count > 5 ? (sizes.count+1)/2 : sizes.count
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:7),count:columns),spacing:7) {
                ForEach(Array(sizes.enumerated()),id:\.element) { offset, size in
                    let isChosen = size == chosen
                    let scale = CGFloat(offset)/CGFloat(sizes.count-1)
                    Button {
                        control.chooseSize(size)
                    } label:{
                        VStack(spacing:4) {
                            Text("Aa").font(.system(size:24 - scale*10,weight:.medium,design:.rounded))
                                .frame(height:26)
                            Text(size.label).font(.system(size:11,weight:.medium)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.74)
                        }
                        .foregroundStyle(isChosen ? Color.jade : .primary)
                        .frame(maxWidth:.infinity).frame(height:sizes.count > 5 ? 54 : 61)
                        .background(isChosen ? selected : card,in:RoundedRectangle(cornerRadius:10))
                        .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(isChosen ? Color.jade : Color.primary.opacity(0.08),lineWidth:isChosen ? 1.5 : 1) }
                    }.buttonStyle(Highlight(radius:10)).accessibilityLabel("缩放至 \(size.label)")
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
    }

    private func options(_ screen:MonitorInfo, _ draft:ScreenMode) -> some View {
        let sizes = screen.sizes(hiDPI:draft.isHiDPI)
        let same = sizes.filter { $0.similar(to:screen.current.size) }
        let other = sizes.filter { !$0.similar(to:screen.current.size) }
        let rates = screen.variants(draft.size)
        let alternatives = screen.otherRates(for:draft)
        let canToggle = screen.choices.contains { $0.isHiDPI != draft.isHiDPI }
        return VStack(spacing:0) {
            row("rectangle.expand.vertical","分辨率") {
                Menu {
                    if !same.isEmpty {
                        Section("与当前画面比例相近") {
                            resolutionChoices(same,draft:draft)
                        }
                    }
                    if !other.isEmpty {
                        Section("其他比例") { resolutionChoices(other,draft:draft) }
                    }
                } label:{ menuLabel(draft.size.label) }
                .menuStyle(.borderlessButton).fixedSize().disabled(sizes.count < 2)
                .accessibilityLabel("选择分辨率").accessibilityValue(draft.size.label)
            }
            Divider()
            row("waveform.path.ecg","刷新率") {
                Menu {
                    Section("所选分辨率") {
                        ForEach(rates,id:\.self) { mode in
                            Button { control.chooseRate(mode.milliHz) } label:{
                                if mode == draft { Label(mode.rateLabel,systemImage:"checkmark") }
                                else { Text(mode.rateLabel) }
                            }
                        }
                    }
                    if !alternatives.isEmpty {
                        Section("同时更改分辨率") {
                            ForEach(alternatives,id:\.self) { mode in
                                Button("\(mode.rateLabel)  ·  \(mode.size.label)") {
                                    control.chooseSize(mode.size)
                                    control.chooseRate(mode.milliHz)
                                }
                            }
                        }
                    }
                } label:{ menuLabel(draft.rateLabel) }
                .menuStyle(.borderlessButton).fixedSize().disabled(rates.count + alternatives.count < 2)
                .accessibilityLabel("选择刷新率").accessibilityValue(draft.rateLabel)
            }
            Divider()
            row("sparkle.magnifyingglass","HiDPI") {
                if !canToggle {
                    Text(draft.isHiDPI ? "仅支持 HiDPI" : "系统未提供此模式").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("HiDPI",isOn:Binding(get:{ draft.isHiDPI },set:{ control.setHiDPI($0) }))
                    .toggleStyle(.switch).labelsHidden().disabled(!canToggle)
                    .accessibilityLabel("HiDPI").help("切换时优先保留界面尺寸，若无对应模式会选择相近分辨率。")
            }
        }
        .padding(.horizontal,14).background(card,in:RoundedRectangle(cornerRadius:13))
        .overlay { RoundedRectangle(cornerRadius:13).strokeBorder(Color.primary.opacity(0.075)) }
    }

    private func menuLabel(_ value:String) -> some View {
        Text(value).monospacedDigit().font(.system(size:13,weight:.semibold))
            .foregroundStyle(Color.jade).lineLimit(1)
    }

    private func row<Content:View>(_ icon:String, _ text:String, @ViewBuilder content:()->Content) -> some View {
        HStack(spacing:9) {
            Image(systemName:icon).font(.system(size:15)).foregroundStyle(Color.jade).frame(width:20)
            Text(text).font(.system(size:13,weight:.medium))
            Spacer()
            content()
        }.frame(height:45)
    }

    @ViewBuilder
    private func resolutionChoices(_ sizes:[ScreenSize],draft:ScreenMode) -> some View {
        ForEach(sizes,id:\.self) { size in
            Button { control.chooseSize(size) } label:{
                if size == draft.size { Label(size.label,systemImage:"checkmark") }
                else { Text(size.label) }
            }
        }
    }

    private func explanation(_ screen: MonitorInfo, _ draft:ScreenMode) -> some View {
        let mismatch = !draft.size.similar(to:screen.current.size)
        let modeNote = mismatch ? "画面比例与当前不同，可能出现黑边或拉伸。" :
            (draft.isHiDPI ? "HiDPI 用更多像素绘制文字和图标。" : "标准模式以界面分辨率渲染。")
        return HStack(alignment:.firstTextBaseline,spacing:6) {
            Image(systemName:mismatch ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(mismatch ? Color.orange : .secondary)
            Text("渲染尺寸 \(draft.size.backing) 像素。\(modeNote)")
                .foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal:false,vertical:true)
        }.font(.system(size:12))
    }

    private func confirmation(_ screen:MonitorInfo, _ draft:ScreenMode) -> some View {
        VStack(spacing:16) {
            ZStack {
                Circle().stroke(Color.jade.opacity(0.14),lineWidth:6)
                Circle().trim(from:0,to:Double(control.secondsLeft)/Double(control.previewSeconds))
                    .stroke(Color.jade,style:StrokeStyle(lineWidth:6,lineCap:.round)).rotationEffect(.degrees(-90))
                Text("\(control.secondsLeft)").font(.system(size:32,weight:.semibold,design:.rounded)).monospacedDigit()
            }.frame(width:82,height:82).padding(.bottom,7)
            Text("保留新的显示设置？").font(.system(size:22,weight:.bold))
            Text(screen.name).font(.headline).foregroundStyle(.secondary).lineLimit(1)
            Text(draft.summary).font(.system(size:16,weight:.medium)).monospacedDigit()
            if let original = control.original {
                Text("倒计时结束将还原至 \(original.summary)").font(.system(size:12)).foregroundStyle(.secondary)
            }
            HStack(spacing:12) {
                Button("立即还原") { control.revert() }.keyboardShortcut(.cancelAction)
                Button("保留设置") { control.keep() }.buttonStyle(.borderedProminent)
            }.controlSize(.large).padding(.top,6)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}
