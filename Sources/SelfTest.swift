import Foundation
import CoreAudio

/// 命令行自检：验证设备枚举、聚合设备创建/切换默认输出/恢复/销毁、音量读写。
/// 不启动任何界面，直接在终端输出结果并以退出码表达成败：
///   0 = 通过，1 = 有检查项失败，2 = 环境没有可用输出设备（跳过，CI 可视为通过）。
///
/// 自检会短暂把系统默认输出切到聚合设备并改写一次子设备音量，
/// 所有改动都会在退出前还原；正在播放音频时请勿运行。
enum SelfTest {
    static func run() -> Never {
        print("== MultiOut 自检 ==")
        let manager = AudioDeviceManager.shared
        let volumeController = VolumeController()
        let aggregate = AggregateController()

        // [0] 环境检查：没有任何输出设备时直接跳过，避免 CI 上把环境问题当成失败
        guard let original = manager.defaultOutputDevice() else {
            print("[0] ⚠️ 未发现系统默认输出设备，跳过自检（退出码 2）")
            exit(2)
        }
        let devices = manager.allOutputDevices()
        print("[1] 发现输出设备 \(devices.count) 台：")
        for device in devices {
            print("      - \(device.name)（\(device.transportDescription)）")
        }
        guard !devices.isEmpty else {
            print("[1] ⚠️ 没有可用的输出设备，跳过自检（退出码 2）")
            exit(2)
        }
        print("[2] 当前默认输出：\(original.name)")
        print("      注意：自检会短暂切换系统输出，结束时会还原")

        var passed = true
        var volumeBackup: (id: AudioDeviceID, channels: [UInt32], value: Double)?

        // [3] 创建聚合设备（优先用内置扬声器做子设备）
        let sub = devices.first { $0.transportType == kAudioDeviceTransportTypeBuiltIn } ?? devices[0]
        print("[3] 创建聚合设备（子设备：\(sub.name)）...")
        if let error = aggregate.start(subDevices: [sub]) {
            print("      ✗ \(error)")
            passed = false
        } else {
            print("      ✓ id=\(aggregate.aggregateID)  uid=\(aggregate.aggregateUID)")

            // [4] 默认输出是否切到聚合设备
            let nowDefault = manager.defaultOutputDevice()
            if nowDefault?.uid == aggregate.aggregateUID {
                print("[4] 系统默认输出已切换到聚合设备 ✓")
            } else {
                print("[4] ✗ 默认输出切换失败（当前：\(nowDefault?.name ?? "无")）")
                passed = false
            }

            // [5] 子设备音量写入/读回
            let channels = volumeController.settableChannels(for: sub.id)
            if channels.isEmpty {
                print("[5] 子设备不支持软件音量写入，跳过音量测试")
            } else {
                let before = volumeController.volume(for: sub.id, channels: channels) ?? 0.75
                volumeBackup = (sub.id, channels, before)
                let setOK = volumeController.setVolume(0.5, deviceID: sub.id, channels: channels)
                let after = volumeController.volume(for: sub.id, channels: channels)
                if setOK, let after, abs(after - 0.5) < 0.02 {
                    print("[5] 音量写入/读回：\(before) → 0.5 → \(after) ✓")
                } else {
                    print("[5] ✗ 音量写入或读回失败（set=\(setOK), read=\(String(describing: after))）")
                    passed = false
                }
            }

            // [6] 关闭同播：恢复默认输出并销毁聚合设备
            let restoredFlag = aggregate.stop()
            let restored = manager.defaultOutputDevice()
            if restoredFlag, restored?.uid == original.uid {
                print("[6] 默认输出已恢复：\(restored!.name) ✓")
            } else if !restoredFlag {
                // 原设备不在了（例如自检选中的是临时外接设备）时允许兜底，但要明确告知
                print("[6] ⚠️ 原默认输出不可用，已切到：\(restored?.name ?? "无")")
            } else {
                print("[6] ✗ 默认输出恢复失败（当前：\(restored?.name ?? "无")）")
                passed = false
            }
        }

        // [7] 验证「多输出堆叠」生效：两台立体声子设备 → 聚合设备应只暴露 2 个输出声道
        //     （若暴露 4 声道，说明创建成了声道拼接的普通聚合设备，音频只会进第一台）
        if let other = devices.first(where: { $0.id != sub.id }) {
            let subList: [[String: Any]] = [sub, other].map {
                [kAudioSubDeviceUIDKey: $0.uid, kAudioSubDeviceDriftCompensationKey: 1]
            }
            let desc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "MultiOut 自检临时",
                kAudioAggregateDeviceUIDKey: MultiOutConfig.aggregateUIDPrefix
                    + "selftest-" + UUID().uuidString.lowercased(),
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: true,
                kAudioAggregateDeviceSubDeviceListKey: subList,
                kAudioAggregateDeviceMainSubDeviceKey: sub.uid,
            ]
            var tempID = AudioDeviceID(0)
            if AudioHardwareCreateAggregateDevice(desc as CFDictionary, &tempID) == noErr {
                let channelCount = CA.outputChannelCount(tempID)
                AudioHardwareDestroyAggregateDevice(tempID)
                if channelCount == 2 {
                    print("[7] 多输出堆叠验证：两台立体声子设备 → 聚合设备仅 2 声道（音频复制到每台）✓")
                } else {
                    print("[7] ✗ 聚合设备暴露了 \(channelCount) 声道，预期 2（stacked 未生效）")
                    passed = false
                }
            } else {
                print("[7] ⚠️ 临时双设备聚合创建失败，跳过堆叠验证")
            }
        } else {
            print("[7] 只有一台输出设备，跳过堆叠验证")
        }

        // 收尾：无论中间成败，都必须把系统输出和音量还原
        aggregate.stopWithoutRestore()
        if let current = manager.defaultOutputDevice(), current.uid != original.uid {
            _ = manager.setDefaultOutput(original.id)
        }
        if let backup = volumeBackup {
            _ = volumeController.setVolume(backup.value, deviceID: backup.id, channels: backup.channels)
            print("      已还原子设备音量 \(backup.value)")
        }
        let finalDefault = manager.defaultOutputDevice()
        if finalDefault?.uid == original.uid {
            print("      已还原系统默认输出：\(original.name)")
        } else {
            print("      ⚠️ 系统默认输出为：\(finalDefault?.name ?? "无")（原为 \(original.name)）")
        }

        print(passed ? "== 自检通过 ✓ ==" : "== 自检未完全通过 ✗ ==")
        exit(passed ? 0 : 1)
    }
}
