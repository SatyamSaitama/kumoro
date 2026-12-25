import Foundation

/// The Mac's own volume, brightness and media keys, as the model's `k` line can press them.
/// No app needs focus, so these skip the window checks other shortcuts get; the result reads the new level back.
enum KumoroSystemKey: Equatable {
    case press(action: String)
    case level(action: String, percent: Int)

    static let names: [String: String] = [
        "volumeup": "volume_up", "volumedown": "volume_down", "mute": "mute", "unmute": "unmute",
        "brightnessup": "brightness_up", "brightnessdown": "brightness_down",
        "playpause": "play_pause", "nexttrack": "next_track", "previoustrack": "previous_track",
    ]

    init?(_ combo: String) {
        let t = combo.lowercased().replacingOccurrences(of: " ", with: "")
        if let action = Self.names[t] { self = .press(action: action); return }
        for name in ["volume", "brightness"] where t.hasPrefix(name + "=") {
            guard let n = Int(t.dropFirst(name.count + 1).replacingOccurrences(of: "%", with: "")), (0...100).contains(n) else { return nil }
            self = .level(action: name + "_set", percent: n)
            return
        }
        return nil
    }

    /// One line for the prompt, so the model knows these keys exist.
    static let guidance = "Mac keys, no window needed: k volumeup, k volumedown, k mute, k brightnessup, k brightnessdown, k volume=40, k brightness=70, k playpause, k nexttrack."

    @MainActor func perform() async throws -> String {
        switch self {
        case .press(let action): return try await SystemControls.run(action, value: nil)
        case .level(let action, let n): return try await SystemControls.run(action, value: String(n))
        }
    }
}
