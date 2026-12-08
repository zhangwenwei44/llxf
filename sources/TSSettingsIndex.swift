//
//  TSSettingsIndex.swift
//  TrollSpeed
//
//  Created by Lessica on 2024/1/25.
//

import Foundation
import UIKit

enum HUDQuotaInfo {

    static let gigabyte: Double = 1073741824.0

    private static let globalPlistPath = "/var/mobile/Library/Preferences/ch.xxtou.hudapp.quota.plist"

    private static var dictionary: [String: Any] {
        if let contents = NSDictionary(contentsOfFile: globalPlistPath) as? [String: Any] {
            return contents
        }
        if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            let fallback = library.appendingPathComponent("ch.xxtou.hudapp.quota.plist").path
            if let contents = NSDictionary(contentsOfFile: fallback) as? [String: Any] {
                return contents
            }
        }
        return [:]
    }

    static var isEnabled: Bool {
        (dictionary[HUDUserDefaultsKeyUsesDataQuota] as? NSNumber)?.boolValue ?? false
    }

    static var cellularTotalBytes: Double {
        (dictionary[HUDUserDefaultsKeyCellularQuotaTotalBytes] as? NSNumber)?.doubleValue ?? legacyTotalBytes
    }

    static var cellularUsedBytes: Double {
        (dictionary[HUDUserDefaultsKeyCellularQuotaUsedBytes] as? NSNumber)?.doubleValue ?? legacyUsedBytes
    }

    private static var legacyTotalBytes: Double {
        (dictionary[HUDUserDefaultsKeyDataQuotaTotalBytes] as? NSNumber)?.doubleValue ?? 0
    }

    private static var legacyUsedBytes: Double {
        (dictionary[HUDUserDefaultsKeyDataQuotaUsedBytes] as? NSNumber)?.doubleValue ?? 0
    }

    static var wifiProfiles: [String: [String: Any]] {
        (dictionary[HUDUserDefaultsKeyWifiQuotaProfiles] as? [String: [String: Any]]) ?? [:]
    }

    static var wifiProfileCount: Int {
        wifiProfiles.count
    }

    static var currentNetworkType: Int {
        (dictionary[HUDUserDefaultsKeyCurrentNetworkType] as? NSNumber)?.intValue ?? 0
    }

    static var currentSSID: String? {
        let ssid = dictionary[HUDUserDefaultsKeyCurrentWifiSSID] as? String
        return (ssid?.isEmpty == false) ? ssid : nil
    }

    static var wifiDisplayName: String? {
        let name = dictionary[HUDUserDefaultsKeyWifiDisplayName] as? String
        return (name?.isEmpty == false) ? name : nil
    }

    static func wifiProfileTotal(_ ssid: String) -> Double {
        (wifiProfiles[ssid]?["total"] as? NSNumber)?.doubleValue ?? 0
    }

    static func wifiProfileUsed(_ ssid: String) -> Double {
        (wifiProfiles[ssid]?["used"] as? NSNumber)?.doubleValue ?? 0
    }

    static func formatted(_ bytes: Double) -> String {
        guard bytes > 0 else { return "0 KB" }
        if bytes >= gigabyte {
            return String(format: "%.2f GB", bytes / gigabyte)
        }
        if bytes >= 1048576.0 {
            return String(format: "%.0f MB", bytes / 1048576.0)
        }
        return String(format: "%.0f KB", bytes / 1024.0)
    }
}

enum HUDAppearance {

    private static let defaultsPlistPath = "/var/mobile/Library/Preferences/ch.xxtou.hudapp.plist"

    private static var dictionary: [String: Any] {
        if let contents = NSDictionary(contentsOfFile: defaultsPlistPath) as? [String: Any] {
            return contents
        }
        if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            let fallback = library.appendingPathComponent("ch.xxtou.hudapp.plist").path
            if let contents = NSDictionary(contentsOfFile: fallback) as? [String: Any] {
                return contents
            }
        }
        return [:]
    }

    static var liquidColorIndex: Int {
        let raw = dictionary[HUDUserDefaultsKeyLiquidColorIndex] as? NSNumber
        if let value = raw?.intValue, value >= 0 && value <= 5 { return value }
        return 0
    }

    static var fontSizeMode: Int {
        let raw = dictionary[HUDUserDefaultsKeyFontSizeMode] as? NSNumber
        if let value = raw?.intValue, value >= 0 && value <= 2 { return value }
        /* Migrate the legacy two-state large-font toggle into the three-way mode. */
        let large = (dictionary[HUDUserDefaultsKeyUsesLargeFont] as? NSNumber)?.boolValue ?? false
        return large ? 2 : 1
    }

    static var colorNames: [String] {
        return ["翡翠绿", "海洋蓝", "梦幻紫", "落日橙", "玫红", "青碧"]
    }

    /* Gradient pair mirroring AppLiquidColorPair in RootViewController.mm, so the
       settings switch/active highlight can follow the user-chosen liquid colour. */
    static var liquidColorPair: (left: UIColor, right: UIColor) {
        switch liquidColorIndex {
        case 1: return (UIColor(red: 0.45, green: 0.78, blue: 1.00, alpha: 1.0),
                         UIColor(red: 0.16, green: 0.48, blue: 0.95, alpha: 1.0))
        case 2: return (UIColor(red: 0.78, green: 0.60, blue: 1.00, alpha: 1.0),
                         UIColor(red: 0.50, green: 0.28, blue: 0.92, alpha: 1.0))
        case 3: return (UIColor(red: 1.00, green: 0.78, blue: 0.42, alpha: 1.0),
                         UIColor(red: 0.95, green: 0.48, blue: 0.16, alpha: 1.0))
        case 4: return (UIColor(red: 1.00, green: 0.55, blue: 0.62, alpha: 1.0),
                         UIColor(red: 0.92, green: 0.20, blue: 0.38, alpha: 1.0))
        case 5: return (UIColor(red: 0.40, green: 0.95, blue: 0.90, alpha: 1.0),
                         UIColor(red: 0.12, green: 0.70, blue: 0.72, alpha: 1.0))
        default: return (UIColor(red: 0.22, green: 0.92, blue: 0.52, alpha: 1.0),
                          UIColor(red: 0.03, green: 0.60, blue: 0.34, alpha: 1.0))
        }
    }
}

enum TSSettingsIndex: Int, CaseIterable {
    case hudSwitch = 0
    case usesDataQuota
    case cellularQuotaTotalBytes
    case wifiQuotaManage
    case resetDataQuotaUsage
    case clearAllData
    case freePosition
    case passthroughMode
    case keepInPlace
    case hideAtSnapshot
    case singleLineMode
    case usesInvertedColor
    case usesRotation
    case usesLargeFont
    case usesArrowPrefixes
    case usesBitrate
    case liquidColor
    case wifiDisplayName

    var isSwitch: Bool {
        switch self {
        case .cellularQuotaTotalBytes, .wifiQuotaManage, .resetDataQuotaUsage, .clearAllData,
             .usesBitrate, .usesInvertedColor, .usesLargeFont, .usesArrowPrefixes,
             .liquidColor, .wifiDisplayName:
            return false
        default:
            return true
        }
    }

    var key: String {
        switch self {
        case .hudSwitch:
            return "hudSwitch"
        case .passthroughMode:
            return HUDUserDefaultsKeyPassthroughMode
        case .keepInPlace:
            return HUDUserDefaultsKeyKeepInPlace
        case .hideAtSnapshot:
            return HUDUserDefaultsKeyHideAtSnapshot
        case .singleLineMode:
            return HUDUserDefaultsKeySingleLineMode
        case .usesInvertedColor:
            return HUDUserDefaultsKeyUsesInvertedColor
        case .usesRotation:
            return HUDUserDefaultsKeyUsesRotation
        case .usesLargeFont:
            return HUDUserDefaultsKeyUsesLargeFont
        case .usesArrowPrefixes:
            return HUDUserDefaultsKeyUsesArrowPrefixes
        case .usesBitrate:
            return HUDUserDefaultsKeyUsesBitrate
        case .liquidColor:
            return HUDUserDefaultsKeyLiquidColorIndex
        case .wifiDisplayName:
            return HUDUserDefaultsKeyWifiDisplayName
        case .usesDataQuota:
            return HUDUserDefaultsKeyUsesDataQuota
        case .cellularQuotaTotalBytes:
            return HUDUserDefaultsKeyCellularQuotaTotalBytes
        case .wifiQuotaManage:
            return "wifiQuotaManage"
        case .resetDataQuotaUsage:
            return HUDUserDefaultsKeyResetAllDataQuotaUsage
        case .clearAllData:
            return "clearAllData"
        case .freePosition:
            return "freePosition"
        }
    }

    var title: String {
        switch self {
        case .hudSwitch:
            return "悬浮窗开关"
        case .passthroughMode:
            return NSLocalizedString("Pass-through", comment: "TSSettingsIndex")
        case .keepInPlace:
            return NSLocalizedString("Keep In-place", comment: "TSSettingsIndex")
        case .hideAtSnapshot:
            return NSLocalizedString("Hide @snapshot", comment: "TSSettingsIndex")
        case .singleLineMode:
            return NSLocalizedString("Incoming Only", comment: "TSSettingsIndex")
        case .usesInvertedColor:
            return NSLocalizedString("Appearance", comment: "TSSettingsIndex")
        case .usesRotation:
            return NSLocalizedString("Landscape", comment: "TSSettingsIndex")
        case .usesLargeFont:
            return NSLocalizedString("Size", comment: "TSSettingsIndex")
        case .usesArrowPrefixes:
            return NSLocalizedString("Prefixes", comment: "TSSettingsIndex")
        case .usesBitrate:
            return NSLocalizedString("Unit", comment: "TSSettingsIndex")
        case .liquidColor:
            return "颜色"
        case .wifiDisplayName:
            return "WiFi 名称"
        case .usesDataQuota:
            return "流量统计"
        case .cellularQuotaTotalBytes:
            return "4G 可用流量"
        case .wifiQuotaManage:
            return "WiFi 可用流量"
        case .resetDataQuotaUsage:
            return "清零全部用量"
        case .clearAllData:
            return "清空全部数据"
        case .freePosition:
            return "自由位置"
        }
    }

    func subtitle(highlighted: Bool, restartRequired: Bool) -> String {
        switch self {
        case .hudSwitch:
            return highlighted ? "已打开" : "已关闭"
        case .passthroughMode:
            if restartRequired {
                return NSLocalizedString("Re-open to apply", comment: "TSSettingsIndex")
            } else {
                return highlighted ? NSLocalizedString("ON", comment: "TSSettingsIndex") : NSLocalizedString("OFF", comment: "TSSettingsIndex")
            }
        case .keepInPlace: fallthrough
        case .hideAtSnapshot: fallthrough
        case .singleLineMode:
            return highlighted ? NSLocalizedString("ON", comment: "TSSettingsIndex") : NSLocalizedString("OFF", comment: "TSSettingsIndex")
        case .usesInvertedColor:
            return highlighted ? NSLocalizedString("Inverted", comment: "TSSettingsIndex") : NSLocalizedString("Classic", comment: "TSSettingsIndex")
        case .usesRotation:
            return highlighted ? NSLocalizedString("Follow", comment: "TSSettingsIndex") : NSLocalizedString("Hide", comment: "TSSettingsIndex")
        case .usesLargeFont:
            switch HUDAppearance.fontSizeMode {
            case 0: return "较小"
            case 2: return "较大"
            default: return "标准"
            }
        case .usesArrowPrefixes:
            return highlighted ? NSLocalizedString("↑↓", comment: "TSSettingsIndex") : NSLocalizedString("▲▼", comment: "TSSettingsIndex")
        case .usesBitrate:
            return highlighted ? NSLocalizedString("b/s", comment: "TSSettingsIndex") : NSLocalizedString("B/s", comment: "TSSettingsIndex")
        case .liquidColor:
            let index = HUDAppearance.liquidColorIndex
            let names = HUDAppearance.colorNames
            return names.indices.contains(index) ? names[index] : names[0]
        case .wifiDisplayName:
            return HUDQuotaInfo.wifiDisplayName ?? "已连接WiFi"
        case .usesDataQuota:
            return highlighted ? "开" : "关"
        case .cellularQuotaTotalBytes:
            let total = HUDQuotaInfo.cellularTotalBytes
            if total > 0 {
                let remaining = max(total - HUDQuotaInfo.cellularUsedBytes, 0)
                return "剩余 \(HUDQuotaInfo.formatted(remaining))"
            }
            return "未设置"
        case .wifiQuotaManage:
            let count = HUDQuotaInfo.wifiProfileCount
            return count > 0 ? "\(count) 个 WiFi 已设置" : "未设置"
        case .resetDataQuotaUsage:
            return HUDQuotaInfo.formatted(HUDQuotaInfo.cellularUsedBytes)
        case .clearAllData:
            return "删除 4G/WiFi 配额与全部 WiFi 设置"
        case .freePosition:
            return highlighted ? "已开启" : "关闭"
        }
    }
}
