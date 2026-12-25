import SwiftUI
import AppKit

@main
struct GlideMouseApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MouseMenu(model: model)
        } label: {
            Image(systemName: model.isRunning ? "computermouse.fill" : "computermouse")
        }
        Settings {
            SettingsView(model: model)
        }
    }
}

private struct MouseMenu: View {
    @ObservedObject var model: AppModel
    
    var body: some View {
        Text("GlideMouse · \(model.statusTitle)")
        if !model.accessibilityGranted || model.status == .inputMonitoringRequired {
            Button("检查并请求所需权限…") { model.requestPermissions() }
        }
        Toggle("启用手势与滚轮", isOn: $model.settings.enabled)
        Button("重建事件监听") { model.recover() }
            .disabled(!model.settings.enabled)
        Divider()
        Button("设置…") { model.showSettings() }.keyboardShortcut(",")
        Button("退出 GlideMouse") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    
    var body: some View {
        TabView(selection: $model.selectedSettingsTab) {
            gestures.tabItem { Label("手势", systemImage: "hand.draw") }.tag(0)
            scrolling.tabItem { Label("滚轮", systemImage: "arrow.up.and.down") }.tag(1)
            diagnostics.tabItem { Label("状态与权限", systemImage: "checkmark.shield") }.tag(2)
        }
        .padding(20)
        .frame(width: 650, height: 540)
        .alert("GlideMouse", isPresented: Binding(get: { model.message != nil },
                                                 set: { if !$0 { model.message = nil } })) {
            Button("好") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    private var gestures: some View {
        Form {
            Section {
                Toggle("启用 GlideMouse", isOn: $model.settings.enabled)
            }
            Section("侧键手势") {
                Toggle("接管第 4、5 号侧键", isOn: $model.settings.sideButtonsEnabled)
                LabeledContent("4 / 5 键 + 左右拖动", value: "切换桌面")
                LabeledContent("5 键 + 向上拖动", value: "调度中心")
                LabeledContent("单击 4 / 5 键", value: "返回 / 前进（⌘[ / ⌘]）")
                Toggle("向右拖动切到左侧桌面", isOn: $model.settings.invertSpaceDirection)
                HStack {
                    Text("拖动识别距离")
                    Slider(value: $model.settings.gestureThreshold, in: 6...60, step: 1)
                    Text("\(Int(model.settings.gestureThreshold)) pt").monospacedDigit().frame(width: 55)
                }
                Text("按住侧键拖动后松开执行；未达到距离则按单击处理。未设置的方向不会误触前进／返回。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("中键") {
                Toggle("按住中键拖动，自由滚动", isOn: $model.settings.middleDragEnabled)
                Text("中键轻点仍是正常中键点击。按住修饰键时，侧键和中键保持原生行为。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var scrolling: some View {
        Form {
            Section("平滑滚轮") {
                Toggle("启用平滑滚轮", isOn: $model.settings.smoothScrollEnabled)
                HStack {
                    Text("滚轮速度")
                    Slider(value: $model.settings.scrollSpeed, in: 0.25...5, step: 0.25)
                    Text(String(format: "%.2f×", model.settings.scrollSpeed))
                        .monospacedDigit().frame(width: 60)
                }.disabled(!model.settings.smoothScrollEnabled)
                Text("按设备身份区分鼠标与触控板。已识别鼠标的连续滚动也可反转；已有原生滚动阶段时不叠加第二次平滑。按住 Control、Option 或 Command 暂停处理。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("方向") {
                Toggle("垂直滚轮方向反转", isOn: $model.settings.reverseVertical)
                Toggle("水平滚轮方向反转", isOn: $model.settings.reverseHorizontal)
                Text("在系统当前滚轮方向的基础上反转；默认仅反转垂直方向。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("设备兼容") {
                Toggle("处理无法识别设备的非连续刻度滚轮", isOn: $model.settings.allowUnidentifiedDiscreteWheels)
                Text("已识别触控板始终透传；身份不明的连续事件不处理，避免误改触控板。HID 身份桥接使用可选私有接口，接口缺失会保守退回。若使用特殊驱动，可关闭兼容选项。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("排除应用") {
                Text("在这些应用前台时，保持原生鼠标行为。每行填写一个 bundle identifier。")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: Binding(
                    get: { model.settings.excludedBundleIDs.joined(separator: "\n") },
                    set: { model.setExcludedApplications($0) }))
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                Text("例如 com.apple.Safari。首版是全局滚轮速度，暂不支持按鼠标单独调速。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var diagnostics: some View {
        Form {
            Section("运行状态") {
                LabeledContent("事件监听", value: model.statusTitle)
                LabeledContent("最近操作", value: model.lastActivity)
                LabeledContent("最近滚轮设备", value: model.lastScrollDevice)
                LabeledContent("本次启动自动恢复次数", value: String(model.recoveryCount))
                Button("查看手势诊断（仅内存计数）") { model.showGestureDiagnostic() }
                Button("重建事件监听（无需重启应用）") { model.recover() }
                    .disabled(!model.settings.enabled)
            }
            Section("系统权限") {
                LabeledContent("辅助功能", value: model.accessibilityGranted ? "已授权" : "需要授权")
                if !model.accessibilityGranted {
                    Button("授权辅助功能") { model.requestPermissions() }
                    Button("打开辅助功能设置") { model.openPrivacy("Privacy_Accessibility") }
                    Text("用于识别鼠标手势和发送快捷键。请在系统设置中允许 GlideMouse。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.status == .inputMonitoringRequired {
                    LabeledContent("附加监听权限", value: model.inputMonitoringGranted ? "已允许，需重试监听" : "当前环境需要授权")
                    Button(model.inputMonitoringGranted ? "重试事件监听" : "允许附加输入监听") {
                        if model.inputMonitoringGranted { model.recover() }
                        else { model.requestPermissions() }
                    }
                    Button("打开输入监控设置") { model.openPrivacy("Privacy_ListenEvent") }
                    Text("辅助功能已授权，但实际事件监听被拒绝。仅在这种情况下检查附加输入监控权限，不是所有配置都需要它。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("权限有效时直接运行，无需重复申请。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("不需要屏幕录制或完全磁盘访问。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("使用前检查") {
                Text("切换桌面需要 Control + ← / → 可用；调度中心需要 Control + ↑ 可用。至少创建两个桌面。")
                Text("被动观察移动，独立队列发送平滑滚轮；监听失效、睡眠或会话恢复后重建。诊断只显示固定内存状态，不保存输入记录，不联网。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}
