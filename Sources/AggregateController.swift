import Foundation
import CoreAudio

enum MultiOutConfig {
    static let aggregateName = "MultiOut 同播设备"
    static let aggregateUIDPrefix = "com.sakura.multiout.aggregate."
}

/// 聚合设备生命周期管理：
/// 开启同播 = 创建包含所选子设备的聚合设备 → 记住原默认输出 → 把系统默认输出切到聚合设备；
/// 关闭同播 = 恢复原默认输出（仅当默认输出仍是我们的聚合设备时）→ 销毁聚合设备。
///
/// 状态机以「是否持有聚合设备 / 快照」为准，而不是只看 isRunning：
/// 重建过程中 activate 失败时也必须把默认输出和音量还原，否则会留下
/// 「界面显示未运行、系统却停在一个已销毁的设备上」的死状态。
final class AggregateController {
    private struct Snapshot {
        let uid: String
        let volume: Double?
        let channels: [UInt32]
    }

    private(set) var isRunning = false
    private(set) var aggregateID: AudioDeviceID = 0
    private(set) var aggregateUID = ""
    private(set) var subDeviceUIDs: [String] = []

    private var snapshot: Snapshot?
    private let volumeController = VolumeController()

    /// 返回错误信息；nil 表示成功。
    func start(subDevices: [AudioDevice]) -> String? {
        guard !subDevices.isEmpty else { return "没有选择任何输出设备" }
        if isRunning || aggregateID != 0 { return rebuild(subDevices: subDevices) }
        snapshotDefaultOutput()
        if let error = activate(subDevices: subDevices) {
            // 没成功切走默认输出，快照就没用了，别让它留在磁盘上
            clearSnapshot()
            return error
        }
        return nil
    }

    /// 子设备集合变化时重建（蓝牙断连重连、勾选增减）。重建期间原默认输出快照保持不变。
    func rebuild(subDevices: [AudioDevice]) -> String? {
        guard !subDevices.isEmpty else {
            stop()
            return nil
        }
        if snapshot == nil { snapshotDefaultOutput() }
        deactivate()
        if let error = activate(subDevices: subDevices) {
            // 重建失败：把用户原来的默认输出和音量还原，不留死状态
            restoreDefaultOutput()
            clearSnapshot()
            return error
        }
        return nil
    }

    /// 关闭同播：把系统切回同播前的默认输出，并恢复该设备当时的音量。
    /// 返回是否成功还原了「原默认输出」。
    @discardableResult
    func stop() -> Bool {
        guard isRunning || aggregateID != 0 || snapshot != nil else { return false }
        var restored = false
        if isDefaultOurs() {
            restored = restoreDefaultOutput()
        }
        deactivate()
        clearSnapshot()
        return restored
    }

    /// 不恢复默认输出，只销毁聚合设备（用于用户已在系统里手动切换输出的场景）。
    func stopWithoutRestore() {
        deactivate()
        clearSnapshot()
    }

    func isDefaultOurs() -> Bool {
        guard aggregateID != 0 else { return false }
        return AudioDeviceManager.shared.defaultOutputDeviceID() == aggregateID
    }

    // MARK: - Private

    /// 记住开启同播前的默认输出设备及其音量，供关闭时恢复。
    private func snapshotDefaultOutput() {
        let manager = AudioDeviceManager.shared
        guard let def = manager.defaultOutputDevice(), !def.uid.isEmpty else {
            clearSnapshot()
            return
        }
        let channels = volumeController.settableChannels(for: def.id)
        let volume = channels.isEmpty ? nil : volumeController.volume(for: def.id, channels: channels)
        snapshot = Snapshot(uid: def.uid, volume: volume, channels: channels)
        // 落盘一份：App 崩溃/被强杀后，下次启动也能还原到这台设备
        Preferences.lastDefaultUID = def.uid
    }

    @discardableResult
    private func restoreDefaultOutput() -> Bool {
        let manager = AudioDeviceManager.shared
        if let uid = snapshot?.uid, let id = manager.deviceID(forUID: uid) {
            if manager.setDefaultOutput(id) {
                if let volume = snapshot?.volume, let channels = snapshot?.channels, !channels.isEmpty {
                    _ = volumeController.setVolume(volume, deviceID: id, channels: channels)
                }
                return true
            }
        }
        // 原默认设备已不在（耳机拔出等）→ 选一台可用的物理输出兜底，保证关闭后一定有声音
        if let fallback = manager.bestPhysicalOutput() {
            _ = manager.setDefaultOutput(fallback)
        }
        return false
    }

    private func clearSnapshot() {
        snapshot = nil
        Preferences.lastDefaultUID = nil
    }

    private func activate(subDevices: [AudioDevice]) -> String? {
        let subUIDs = subDevices.map { $0.uid }
        // 时钟主机优先选非蓝牙设备（蓝牙时钟抖动大，适合作为被补偿的一方）
        let mainIndex = subDevices.firstIndex {
            $0.transportType != kAudioDeviceTransportTypeBluetooth
                && $0.transportType != kAudioDeviceTransportTypeBluetoothLE
        } ?? 0

        let uid = MultiOutConfig.aggregateUIDPrefix + UUID().uuidString.lowercased()
        // 漂移补偿只给「被补偿」的子设备开启；给时钟主机自己开补偿没有意义，
        // 还会让聚合设备多引入一段不必要的延迟。
        let subList: [[String: Any]] = subDevices.enumerated().map { index, device in
            [kAudioSubDeviceUIDKey: device.uid,
             kAudioSubDeviceDriftCompensationKey: index == mainIndex ? 0 : 1]
        }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: MultiOutConfig.aggregateName,
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: false,
            // 关键：stacked = Audio MIDI Setup 的「多输出设备」——同一份音频复制到每个子设备；
            // 不加这个标志就是普通聚合设备（声道拼接），立体声只会进第一台子设备
            kAudioAggregateDeviceIsStackedKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subList,
            kAudioAggregateDeviceMainSubDeviceKey: subUIDs[mainIndex],
        ]

        var newID = AudioDeviceID(0)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newID)
        guard status == noErr, newID != 0 else {
            return "创建聚合设备失败（Core Audio 错误码 \(status)）"
        }

        aggregateID = newID
        aggregateUID = uid
        subDeviceUIDs = subUIDs

        guard AudioDeviceManager.shared.setDefaultOutput(newID) else {
            AudioHardwareDestroyAggregateDevice(newID)
            aggregateID = 0
            aggregateUID = ""
            subDeviceUIDs = []
            return "聚合设备已创建，但设为系统默认输出失败"
        }
        // coreaudiod 少数情况下会静默回滚默认输出（例如子设备刚被拔掉），
        // 确认一次再宣告成功，避免界面显示「同播中」而声音其实没走聚合设备。
        guard waitForDefaultOutput(newID) else {
            AudioHardwareDestroyAggregateDevice(newID)
            aggregateID = 0
            aggregateUID = ""
            subDeviceUIDs = []
            return "聚合设备已创建，但系统未接受它作为默认输出（子设备可能已断开）"
        }
        isRunning = true
        return nil
    }

    private func waitForDefaultOutput(_ id: AudioDeviceID, attempts: Int = 4) -> Bool {
        for attempt in 0..<attempts {
            if AudioDeviceManager.shared.defaultOutputDeviceID() == id { return true }
            if attempt < attempts - 1 { usleep(20_000) }
        }
        return false
    }

    private func deactivate() {
        if aggregateID != 0 {
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        aggregateID = 0
        aggregateUID = ""
        subDeviceUIDs = []
        isRunning = false
    }
}
