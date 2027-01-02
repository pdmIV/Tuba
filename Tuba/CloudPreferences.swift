import Foundation

/// Canonical JSON-safe representation of an individual user preference value.
enum CloudPrefValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case string(String)
    case endpoint(address: String, model: String)
    case notificationRules([String: ChannelNotificationRule])
    case null

    private enum CodingKeys: String, CodingKey {
        case type, bool, int, string, address, model, rules
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "bool": self = .bool(try container.decode(Bool.self, forKey: .bool))
        case "int": self = .int(try container.decode(Int.self, forKey: .int))
        case "string": self = .string(try container.decode(String.self, forKey: .string))
        case "endpoint":
            let address = try container.decode(String.self, forKey: .address)
            let model = try container.decode(String.self, forKey: .model)
            self = .endpoint(address: address, model: model)
        case "notificationRules":
            self = .notificationRules(try container.decode([String: ChannelNotificationRule].self, forKey: .rules))
        case "null": self = .null
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown preference value type")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let v):
            try container.encode("bool", forKey: .type)
            try container.encode(v, forKey: .bool)
        case .int(let v):
            try container.encode("int", forKey: .type)
            try container.encode(v, forKey: .int)
        case .string(let v):
            try container.encode("string", forKey: .type)
            try container.encode(v, forKey: .string)
        case .endpoint(let address, let model):
            try container.encode("endpoint", forKey: .type)
            try container.encode(address, forKey: .address)
            try container.encode(model, forKey: .model)
        case .notificationRules(let rules):
            try container.encode("notificationRules", forKey: .type)
            try container.encode(rules, forKey: .rules)
        case .null:
            try container.encode("null", forKey: .type)
        }
    }
}

struct CloudSettingEntry: Codable, Equatable, Sendable {
    var value: CloudPrefValue
    var revision: Int64
    var updatedAt: Date
    var deviceID: String
    /// True if explicitly changed by a user (never set for fresh-install defaults).
    var isExplicit: Bool
}

/// Explicit, versioned preference schema. Never uploads arbitrary UserDefaults keys.
struct CloudPreferencesPayload: Codable, Equatable, Sendable {
    var schemaVersion: Int = CloudSchema.currentVersion
    var settings: [String: CloudSettingEntry] = [:]

    enum Key: String, CaseIterable, Sendable {
        // Appearance
        case theme
        case accentRGB
        case progressRGB
        case timestampRGB
        case badgeRGB
        case backgroundRGB
        case surfaceRGB
        case chatOverlayRGB
        case showContinue
        case hideShorts
        case classicMiniPlayer
        case exploreIncludeShorts
        case directShorts
        case preloadShorts
        case showLiveChatOverlay
        case muteHomePreviews

        // Playback
        case autoplay
        case sponsors
        case preferredLanguage

        // Recommendations & feeds
        case signedInHomeMode
        case flowNeuro
        case flowDiscovery
        case flowHistoryLimit

        // Transcript Insights (non-secret configuration only)
        case transcriptProvider
        case transcriptEndpoint

        // Notification preferences (rules only, not cached notification items)
        case notifyCommentReplies
        case channelNotificationRules

        var defaultValue: CloudPrefValue {
            switch self {
            case .theme: .string("Dark")
            case .accentRGB: .int(Palette.red)
            case .progressRGB: .int(Palette.red)
            case .timestampRGB: .int(Palette.red)
            case .badgeRGB: .int(Palette.white)
            case .backgroundRGB: .int(Palette.unset)
            case .surfaceRGB: .int(Palette.unset)
            case .chatOverlayRGB: .int(Palette.unset)
            case .showContinue: .bool(true)
            case .hideShorts, .classicMiniPlayer: .bool(false)
            case .exploreIncludeShorts: .bool(true)
            case .directShorts: .bool(false)
            case .preloadShorts: .bool(true)
            case .showLiveChatOverlay: .bool(true)
            case .muteHomePreviews: .bool(true)
            case .autoplay: .bool(false)
            case .sponsors: .bool(false)
            case .preferredLanguage: .string(PreferredLanguage.system)
            case .signedInHomeMode: .string(HomeMode.hybrid.rawValue)
            case .flowNeuro: .bool(false)
            case .flowDiscovery: .bool(false)
            case .flowHistoryLimit: .int(2000)
            case .transcriptProvider: .string(TranscriptProvider.off.rawValue)
            case .transcriptEndpoint: .null
            case .notifyCommentReplies: .bool(true)
            case .channelNotificationRules: .notificationRules([:])
            }
        }
    }

    static let allowedKeyNames: Set<String> = Set(Key.allCases.map(\.rawValue))

    /// Reads explicitly allowlisted settings from UserDefaults.
    static func readLocal(
        from defaults: UserDefaults,
        previous: CloudPreferencesPayload?,
        deviceID: String,
        explicitKeys: Set<String> = [],
        treatAllNonDefaultAsExplicit: Bool = false,
        now: Date = Date()
    ) -> CloudPreferencesPayload {
        var next = CloudPreferencesPayload(schemaVersion: CloudSchema.currentVersion, settings: [:])
        for key in Key.allCases {
            let value = readValue(for: key, from: defaults)
            let prev = previous?.settings[key.rawValue]
            let isPresent = defaults.object(forKey: key.rawValue) != nil
            let differsFromDefault = value != key.defaultValue
            let markedExplicit = explicitKeys.contains(key.rawValue) || (treatAllNonDefaultAsExplicit && (isPresent || differsFromDefault))

            if let prev {
                if prev.value == value {
                    var entry = prev
                    if markedExplicit && !entry.isExplicit {
                        entry.isExplicit = true
                    }
                    next.settings[key.rawValue] = entry
                } else {
                    next.settings[key.rawValue] = CloudSettingEntry(
                        value: value,
                        revision: prev.revision + 1,
                        updatedAt: now,
                        deviceID: deviceID,
                        isExplicit: true
                    )
                }
            } else if markedExplicit || differsFromDefault {
                next.settings[key.rawValue] = CloudSettingEntry(
                    value: value,
                    revision: 1,
                    updatedAt: now,
                    deviceID: deviceID,
                    isExplicit: markedExplicit || differsFromDefault
                )
            }
        }
        return next
    }

    static func readValue(for key: Key, from defaults: UserDefaults) -> CloudPrefValue {
        switch key {
        case .theme:
            let raw = defaults.string(forKey: key.rawValue) ?? "Dark"
            return .string(["System", "Dark", "OLED Black", "Light"].contains(raw) ? raw : "Dark")
        case .accentRGB, .progressRGB, .timestampRGB, .badgeRGB:
            guard defaults.object(forKey: key.rawValue) != nil else { return key.defaultValue }
            return .int(defaults.integer(forKey: key.rawValue) & 0xFFFFFF)
        case .backgroundRGB, .surfaceRGB, .chatOverlayRGB:
            guard defaults.object(forKey: key.rawValue) != nil else { return key.defaultValue }
            let raw = defaults.integer(forKey: key.rawValue)
            return .int(raw < 0 ? Palette.unset : (raw & 0xFFFFFF))
        case .showContinue, .exploreIncludeShorts, .preloadShorts, .showLiveChatOverlay, .muteHomePreviews, .notifyCommentReplies:
            return .bool(defaults.object(forKey: key.rawValue) as? Bool ?? true)
        case .hideShorts, .classicMiniPlayer, .directShorts, .autoplay, .sponsors, .flowNeuro, .flowDiscovery:
            return .bool(defaults.bool(forKey: key.rawValue))
        case .preferredLanguage:
            return .string(PreferredLanguage.normalize(defaults.string(forKey: key.rawValue)))
        case .signedInHomeMode:
            let raw = defaults.string(forKey: key.rawValue) ?? HomeMode.hybrid.rawValue
            return .string(HomeMode(rawValue: raw)?.rawValue ?? HomeMode.hybrid.rawValue)
        case .flowHistoryLimit:
            guard defaults.object(forKey: key.rawValue) != nil else { return key.defaultValue }
            return .int(min(10_000, max(100, defaults.integer(forKey: key.rawValue))))
        case .transcriptProvider:
            let raw = defaults.string(forKey: key.rawValue) ?? TranscriptProvider.off.rawValue
            return .string(TranscriptProvider(rawValue: raw)?.rawValue ?? TranscriptProvider.off.rawValue)
        case .transcriptEndpoint:
            guard let dict = defaults.dictionary(forKey: key.rawValue),
                  let address = dict["address"] as? String,
                  let model = dict["model"] as? String,
                  let validated = try? TranscriptEndpoint(address: address, model: model) else {
                return .null
            }
            return .endpoint(address: validated.url.absoluteString, model: validated.model)
        case .channelNotificationRules:
            guard let data = defaults.data(forKey: key.rawValue),
                  let decoded = try? JSONDecoder().decode([String: ChannelNotificationRule].self, from: data) else {
                return .notificationRules([:])
            }
            return .notificationRules(decoded)
        }
    }

    /// Writes validated allowlisted values into UserDefaults and returns keys that changed.
    @discardableResult
    func apply(to defaults: UserDefaults) -> Set<String> {
        var changed = Set<String>()
        for key in Key.allCases {
            guard let entry = settings[key.rawValue] else { continue }
            let current = Self.readValue(for: key, from: defaults)
            guard current != entry.value else { continue }
            if writeValue(entry.value, for: key, to: defaults) {
                changed.insert(key.rawValue)
            }
        }
        return changed
    }

    private func writeValue(_ value: CloudPrefValue, for key: Key, to defaults: UserDefaults) -> Bool {
        switch (key, value) {
        case (.theme, .string(let raw)):
            guard ["System", "Dark", "OLED Black", "Light"].contains(raw) else { return false }
            defaults.set(raw, forKey: key.rawValue)
            return true
        case (.accentRGB, .int(let v)), (.progressRGB, .int(let v)), (.timestampRGB, .int(let v)), (.badgeRGB, .int(let v)):
            defaults.set(v & 0xFFFFFF, forKey: key.rawValue)
            return true
        case (.backgroundRGB, .int(let v)), (.surfaceRGB, .int(let v)), (.chatOverlayRGB, .int(let v)):
            defaults.set(v < 0 ? Palette.unset : (v & 0xFFFFFF), forKey: key.rawValue)
            return true
        case (.classicMiniPlayer, .bool(let v)), (.showContinue, .bool(let v)), (.hideShorts, .bool(let v)),
             (.exploreIncludeShorts, .bool(let v)), (.directShorts, .bool(let v)),
             (.preloadShorts, .bool(let v)), (.showLiveChatOverlay, .bool(let v)),
             (.muteHomePreviews, .bool(let v)), (.autoplay, .bool(let v)),
             (.sponsors, .bool(let v)), (.flowNeuro, .bool(let v)),
             (.flowDiscovery, .bool(let v)), (.notifyCommentReplies, .bool(let v)):
            defaults.set(v, forKey: key.rawValue)
            return true
        case (.preferredLanguage, .string(let raw)):
            defaults.set(PreferredLanguage.normalize(raw), forKey: key.rawValue)
            return true
        case (.signedInHomeMode, .string(let raw)):
            guard let mode = HomeMode(rawValue: raw) else { return false }
            defaults.set(mode.rawValue, forKey: key.rawValue)
            return true
        case (.flowHistoryLimit, .int(let v)):
            defaults.set(min(10_000, max(100, v)), forKey: key.rawValue)
            return true
        case (.transcriptProvider, .string(let raw)):
            guard let provider = TranscriptProvider(rawValue: raw) else { return false }
            defaults.set(provider.rawValue, forKey: key.rawValue)
            return true
        case (.transcriptEndpoint, .endpoint(let address, let model)):
            guard let validated = try? TranscriptEndpoint(address: address, model: model) else { return false }
            defaults.set(["address": validated.url.absoluteString, "model": validated.model], forKey: key.rawValue)
            return true
        case (.transcriptEndpoint, .null):
            defaults.removeObject(forKey: key.rawValue)
            return true
        case (.channelNotificationRules, .notificationRules(let rules)):
            guard let data = try? JSONEncoder().encode(rules) else { return false }
            defaults.set(data, forKey: key.rawValue)
            return true
        default:
            return false
        }
    }

    static func fingerprint(of defaults: UserDefaults) -> String {
        let pairs = Key.allCases.map { key -> String in
            let v = readValue(for: key, from: defaults)
            let data = (try? CloudJSON.makeEncoder().encode(v)) ?? Data()
            return key.rawValue + "=" + data.base64EncodedString()
        }.joined(separator: "|")
        return CloudAccountIdentity.sha256Hex(Data(pairs.utf8))
    }

    var hasExplicitSettings: Bool {
        settings.values.contains { $0.isExplicit }
    }
}
