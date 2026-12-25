import Foundation
import Observation

/// Says when a newer Kumoro is out. Asks GitHub for the latest release at most once a day and sends nothing about you.
/// It never downloads or installs anything: you run the install command again.
@MainActor @Observable final class KumoroUpdate {
    static let shared = KumoroUpdate()
    static let repo = "SatyamSaitama/kumoro"
    static let command = "curl -fsSL https://raw.githubusercontent.com/\(repo)/main/install.sh | zsh"
    static let offKey = "kumoro.updateCheck.off", lastKey = "kumoro.updateCheck.last"

    private(set) var newer: String?
    var enabled = !UserDefaults.standard.bool(forKey: offKey) {
        didSet { UserDefaults.standard.set(!enabled, forKey: Self.offKey) }
    }

    /// "v1.10" is newer than "1.9.2". Anything that isn't plain numbers and dots is never newer.
    nonisolated static func isNewer(_ tag: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let p = (s.hasPrefix("v") ? String(s.dropFirst()) : s).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard var a = parts(tag), var b = parts(current) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }

    func checkDaily() async {
        let now = Date().timeIntervalSince1970
        guard enabled, now - UserDefaults.standard.double(forKey: Self.lastKey) > 86_400,
              let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") else { return }
        struct Release: Decodable { let tag_name: String }
        guard let (data, reply) = try? await URLSession.shared.data(from: url), (reply as? HTTPURLResponse)?.statusCode == 200,
              let tag = try? JSONDecoder().decode(Release.self, from: data).tag_name else { return }   // offline: try again next launch
        guard Self.isNewer(tag, than: current) else { UserDefaults.standard.set(now, forKey: Self.lastKey); return }
        newer = tag   // not marked as checked: it's shown on every launch until you update
        KumoroToast.show("Kumoro \(tag) is out. See Settings › About to update.", symbol: "arrow.down.circle.fill", color: .blue)
    }
}
