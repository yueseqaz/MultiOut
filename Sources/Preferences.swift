import Foundation

/// 轻量偏好存储。设备用 UID 记录（重连后 AudioDeviceID 会变，UID 稳定），
/// 这样拔插/蓝牙断连后仍能自动归队。
enum Preferences {
    private enum Key {
        static let selectedUIDs = "selectedDeviceUIDs"
        static let excludeVirtual = "excludeVirtualOutputs"
        static let lastDefaultUID = "lastDefaultOutputUID"
        static let loginItemHint = "loginItemHint"
    }

    private static var defaults: UserDefaults { .standard }

    static var selectedUIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.selectedUIDs) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.selectedUIDs) }
    }

    static func select(_ uid: String) {
        var set = selectedUIDs
        guard !set.contains(uid) else { return }
        set.insert(uid)
        selectedUIDs = set
    }

    static func deselect(_ uid: String) {
        var set = selectedUIDs
        guard set.contains(uid) else { return }
        set.remove(uid)
        selectedUIDs = set
    }

    /// 虚拟输出默认隐藏：默认配置不该把 BlackHole / Loopback 这类设备摆到用户面前。
    static var excludeVirtual: Bool {
        get {
            guard let value = defaults.object(forKey: Key.excludeVirtual) as? Bool else { return true }
            return value
        }
        set { defaults.set(newValue, forKey: Key.excludeVirtual) }
    }

    /// 开启同播前的默认输出 UID，用于异常退出后的恢复。
    static var lastDefaultUID: String? {
        get { defaults.string(forKey: Key.lastDefaultUID) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.lastDefaultUID)
            } else {
                defaults.removeObject(forKey: Key.lastDefaultUID)
            }
        }
    }
}
