import Foundation
import Combine
import CoreAudio

/// 面板数据模型：设备列表、选择状态、音量、聚合设备启停。
final class PanelModel: ObservableObject {
    struct DeviceRow: Identifiable {
        let id: String          // 设备 UID
        var device: AudioDevice
        var selected: Bool
        var volume: Double
        var channels: [UInt32]  // 可写音量通道；空 = 设备不支持软件音量
        var controllable: Bool { !channels.isEmpty }
    }

    @Published private(set) var rows: [DeviceRow] = []
    @Published private(set) var isRunning = false
    @Published private(set) var masterVolume: Double = 0
    @Published private(set) var statusText = "勾选设备后点击「开启同播」"
    @Published private(set) var errorMessage: String?
    @Published private(set) var excludeVirtual = Preferences.excludeVirtual
    @Published private(set) var launchAtLogin = LaunchAtLogin.isEnabled
    @Published private(set) var isApplying = false

    let aggregate = AggregateController()
    private let manager: AudioDeviceManager
    private let volumeController = VolumeController()

    /// 每台设备归一化后的相对音量（最大值始终为 1）。
    /// 总音量拖到 0 时靠它把比例还原，而不是把所有设备拉平。
    private var ratios: [String: Double] = [:]
    private var pendingApply: DispatchWorkItem?

    var canStart: Bool { rows.contains { $0.selected } }
    var masterAdjustable: Bool { rows.contains { $0.selected && $0.controllable } }

    init(manager: AudioDeviceManager = .shared) {
        self.manager = manager
        manager.onDevicesChanged = { [weak self] in self?.handleDevicesChanged() }
        manager.onDefaultOutputChanged = { [weak self] in self?.handleDefaultOutputChanged() }
        manager.startListening()
        refresh()
    }

    func shutdown() {
        cancelPendingApply()
        aggregate.stop()
    }

    // MARK: 刷新

    func refresh() {
        volumeController.invalidateCache()
        let selected = Preferences.selectedUIDs
        var newRows: [DeviceRow] = []
        for device in manager.allOutputDevices() {
            if excludeVirtual && device.transportType == kAudioDeviceTransportTypeVirtual { continue }
            let old = rows.first { $0.id == device.uid }
            let channels = volumeController.settableChannels(for: device.id)
            let readVolume = channels.isEmpty ? nil : volumeController.volume(for: device.id, channels: channels)
            newRows.append(DeviceRow(id: device.uid,
                                     device: device,
                                     selected: selected.contains(device.uid),
                                     volume: readVolume ?? old?.volume ?? 0.8,
                                     channels: channels))
        }
        rows = newRows

        if isRunning {
            // 聚合设备仍在运行时，保证运行中的子设备在界面上处于勾选状态
            for index in rows.indices where aggregate.subDeviceUIDs.contains(rows[index].id) {
                rows[index].selected = true
            }
        }
        launchAtLogin = LaunchAtLogin.isEnabled
        recomputeMasterVolume()
    }

    private func recomputeMasterVolume() {
        let controllable = rows.filter { $0.selected && $0.controllable }
        let maxVolume = controllable.map(\.volume).max() ?? 0
        masterVolume = maxVolume
        guard maxVolume > 0.001 else { return } // 保留上一次的比例，便于从 0 拉回
        for row in controllable {
            ratios[row.id] = row.volume / maxVolume
        }
    }

    // MARK: 用户操作

    func setExcludeVirtual(_ on: Bool) {
        guard on != excludeVirtual else { return }
        excludeVirtual = on
        Preferences.excludeVirtual = on
        if on {
            // 隐藏虚拟设备时，把它们从同播选择里真正移除（否则关掉开关又会莫名其妙回来）
            for row in rows where row.device.transportType == kAudioDeviceTransportTypeVirtual {
                Preferences.deselect(row.id)
            }
            refresh()
            if isRunning { scheduleApply(reason: "正在移除虚拟输出…") }
        } else {
            refresh()
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try LaunchAtLogin.set(on)
            errorMessage = nil
        } catch {
            errorMessage = "开机自启设置失败：\(error.localizedDescription)"
        }
        launchAtLogin = LaunchAtLogin.isEnabled
    }

    func toggleSelection(uid: String, on: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == uid }) else { return }
        rows[index].selected = on
        if on {
            Preferences.select(uid)
        } else {
            Preferences.deselect(uid)
        }
        recomputeMasterVolume()
        // 勾选变化做防抖：连点三台设备只重建一次，避免三次全局输出跳变
        if isRunning { scheduleApply() }
    }

    func startStop() {
        cancelPendingApply()
        if isRunning { stop() } else { applySelection() }
    }

    func stop() {
        cancelPendingApply()
        errorMessage = nil
        let restored = aggregate.stop()
        syncRunState()
        statusText = restored ? "同播已关闭，默认输出已恢复" : "同播已关闭"
    }

    func applySelection() {
        cancelPendingApply()
        errorMessage = nil
        let selected = rows.filter { $0.selected }.map { $0.device }
        guard !selected.isEmpty else {
            if isRunning { stop() }
            statusText = "请先勾选要同播的设备"
            return
        }
        let error = isRunning
            ? aggregate.rebuild(subDevices: selected)
            : aggregate.start(subDevices: selected)
        if let error { errorMessage = error }
        syncRunState()
    }

    func setDeviceVolume(uid: String, _ value: Double) {
        writeVolume(uid: uid, value: value)
        recomputeMasterVolume()
    }

    /// 总音量按比例缩放所有已勾选设备，保持设备之间的相对音量关系。
    func setMaster(_ newValue: Double) {
        let target = min(max(newValue, 0), 1)
        let selectedRows = rows.filter { $0.selected && $0.controllable }
        guard !selectedRows.isEmpty else { return }

        if masterVolume < 0.001 {
            // 从 0 拉起：按保存的比例还原，而不是让所有设备变成同一音量
            let weights = normalizedRatios(for: selectedRows)
            for row in selectedRows {
                writeVolume(uid: row.id, value: target * (weights[row.id] ?? 1))
            }
            masterVolume = target
        } else {
            let scale = target / masterVolume
            for row in selectedRows {
                writeVolume(uid: row.id, value: min(1, row.volume * scale))
            }
            recomputeMasterVolume()
        }
    }

    // MARK: 系统事件

    private func handleDevicesChanged() {
        refresh()
        guard isRunning else { return }
        let desired = Set(rows.filter { $0.selected }.map { $0.id })
        let subMissing = aggregate.subDeviceUIDs.contains { manager.deviceID(forUID: $0) == nil }
        if desired != Set(aggregate.subDeviceUIDs) || subMissing {
            scheduleApply(reason: "设备变化，正在重建同播…")
        }
    }

    private func handleDefaultOutputChanged() {
        guard isRunning, !aggregate.isDefaultOurs() else { return }
        // 用户在系统设置里手动切换了输出：退出同播，但绝不抢回默认输出
        cancelPendingApply()
        aggregate.stopWithoutRestore()
        syncRunState()
        statusText = "检测到你手动切换了系统输出，同播已关闭"
    }

    private func syncRunState() {
        isRunning = aggregate.isRunning
        isApplying = false
        if isRunning {
            statusText = "同播中 · \(aggregate.subDeviceUIDs.count) 台设备"
        }
        recomputeMasterVolume()
    }

    // MARK: 内部工具

    private func writeVolume(uid: String, value: Double) {
        guard let index = rows.firstIndex(where: { $0.id == uid }), rows[index].controllable else { return }
        let clamped = min(max(value, 0), 1)
        guard let deviceID = manager.deviceID(forUID: uid) else { return }
        _ = volumeController.setVolume(clamped, deviceID: deviceID, channels: rows[index].channels)
        rows[index].volume = clamped
    }

    private func normalizedRatios(for selectedRows: [DeviceRow]) -> [String: Double] {
        let maxRatio = selectedRows.map { ratios[$0.id] ?? 1 }.max() ?? 1
        guard maxRatio > 0.0001 else {
            return Dictionary(uniqueKeysWithValues: selectedRows.map { ($0.id, 1) })
        }
        return Dictionary(uniqueKeysWithValues: selectedRows.map { ($0.id, (ratios[$0.id] ?? 1) / maxRatio) })
    }

    private func scheduleApply(reason: String = "正在应用设备变更…") {
        pendingApply?.cancel()
        isApplying = true
        statusText = reason
        let work = DispatchWorkItem { [weak self] in self?.applySelection() }
        pendingApply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cancelPendingApply() {
        pendingApply?.cancel()
        pendingApply = nil
        isApplying = false
    }
}
