import AppKit
import ServiceManagement
import SwiftUI

// Tests can substitute a service without touching the user's login items.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor
final class LoginItem: ObservableObject {
    private let service: LoginItemService
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var failure: String?

    init(service: LoginItemService = SMAppService.mainApp) {
        self.service = service
    }

    var enabled: Bool { status == .enabled }
    var pending: Bool { status == .requiresApproval }

    // System Settings is the source of truth. Opening the panel never registers anything.
    func refresh() {
        let latest = service.status
        if status != latest {
            status = latest
            failure = nil
        }
    }

    func setEnabled(_ requested: Bool) {
        refresh()
        failure = nil
        if requested && (enabled || pending) { return }
        if !requested && !enabled && !pending { return }
        do {
            if requested { try service.register() }
            else { try service.unregister() }
            refresh()
            if requested && !enabled && !pending {
                failure = "未能添加登录项，请在系统设置中检查 Better Cut。"
            } else if !requested && (enabled || pending) {
                failure = "未能移除登录项，请在系统设置中检查 Better Cut。"
            }
        } catch {
            refresh()
            if requested ? (!enabled && !pending) : (enabled || pending) {
                failure = "无法更改登录项。\(error.localizedDescription)"
            }
        }
    }
}

@MainActor
struct LoginItemRow: View {
    @ObservedObject var login: LoginItem

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            Toggle(isOn:Binding(get:{ login.enabled }, set:{ login.setEnabled($0) })) {
                Label("登录时自动启动",systemImage:"power")
            }
            .disabled(login.pending)
            .help("登录这台 Mac 后，Better Cut 会自动在菜单栏运行。")
            if let message = login.failure {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if login.pending {
                Text("等待你在系统设置中允许 Better Cut 登录时启动。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if login.pending || login.failure != nil {
                HStack {
                    Button("打开登录项设置…") { SMAppService.openSystemSettingsLoginItems() }
                    if login.pending { Button("取消申请") { login.setEnabled(false) } }
                }.controlSize(.small)
            }
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }
}
