import SwiftUI
import AppKit

// MARK: - 弹出面板

struct PanelView: View {
    @ObservedObject var model: PanelModel

    private let rowHeight: CGFloat = 34
    private let rowSpacing: CGFloat = 8
    private let maxListHeight: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            deviceList
            options
            Divider()
            masterVolumeRow
            startButton
            footer
        }
        .padding(14)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "hifispeaker.2.fill")
                .foregroundStyle(Color.accentColor)
            Text("MultiOut 多设备同播")
                .font(.headline)
            Spacer()
            if model.isRunning {
                Text("同播中")
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.green.opacity(0.18)))
                    .foregroundStyle(.green)
            }
        }
    }

    /// 设备多时列表滚动，避免把底部的总音量和按钮挤出屏幕；
    /// 设备装得下时用普通 VStack，面板高度随内容自适应。
    private var deviceList: some View {
        Group {
            if needsScrolling {
                ScrollView(.vertical) {
                    listContent
                }
                .scrollIndicators(.automatic)
                .frame(height: maxListHeight)
            } else {
                listContent
            }
        }
    }

    private var needsScrolling: Bool {
        contentHeight > maxListHeight
    }

    private var contentHeight: CGFloat {
        guard !model.rows.isEmpty else { return 44 }
        return CGFloat(model.rows.count) * (rowHeight + rowSpacing) - rowSpacing
    }

    private var listContent: some View {
        VStack(spacing: rowSpacing) {
            if model.rows.isEmpty {
                Text("未发现任何输出设备")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            }
            ForEach(model.rows) { row in
                DeviceRowView(row: row,
                              onToggle: { model.toggleSelection(uid: row.id, on: $0) },
                              onVolume: { model.setDeviceVolume(uid: row.id, $0) })
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var options: some View {
        HStack(spacing: 16) {
            Toggle("排除虚拟输出", isOn: Binding(get: { model.excludeVirtual },
                                              set: { model.setExcludeVirtual($0) }))
                .help("隐藏 BlackHole、Loopback 这类虚拟声卡，避免把回环设备混进同播")
            Toggle("开机自启", isOn: Binding(get: { model.launchAtLogin },
                                           set: { model.setLaunchAtLogin($0) }))
                .help("登录后自动在菜单栏运行 MultiOut")
        }
        .toggleStyle(.checkbox)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var masterVolumeRow: some View {
        HStack(spacing: 10) {
            Text("总音量")
                .font(.callout)
                .frame(width: 46, alignment: .leading)
            Slider(value: Binding(get: { model.masterVolume },
                                  set: { model.setMaster($0) }),
                   in: 0...1)
                .disabled(!model.masterAdjustable)
                .accessibilityLabel("总音量")
                .accessibilityValue("\(Int((model.masterVolume * 100).rounded()))%")
            Text(model.masterAdjustable ? "\(Int((model.masterVolume * 100).rounded()))%" : "—")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private var startButton: some View {
        Button {
            model.startStop()
        } label: {
            Text(model.isRunning ? "关闭同播" : "开启同播")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!model.isRunning && !model.canStart)
    }

    private var footer: some View {
        HStack(alignment: .top) {
            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer()
            Text("v\(AppInfo.version)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct DeviceRowView: View {
    let row: PanelModel.DeviceRow
    let onToggle: (Bool) -> Void
    let onVolume: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { row.selected }, set: onToggle))
                .labelsHidden()
                .accessibilityLabel("同播 \(row.device.name)")
            VStack(alignment: .leading, spacing: 1) {
                Text(row.device.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.device.name)
                Text(row.device.transportDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            if row.controllable {
                Slider(value: Binding(get: { row.volume }, set: onVolume), in: 0...1)
                    .frame(width: 110)
                    .accessibilityLabel("\(row.device.name) 音量")
                    .accessibilityValue("\(Int((row.volume * 100).rounded()))%")
                Text("\(Int((row.volume * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            } else {
                Text("需用设备自身音量键")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(height: 34)
    }
}
