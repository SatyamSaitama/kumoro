import Foundation

/// Loading that can't silently wipe data.
extension AppState {
    /// Fills keys missing from `value` with defaults from `template` (recursively; arrays of objects use the
    /// template's first element). Missing arrays become empty, so older files decode after new fields are added.
    static func deepMerge(_ value: Any, template: Any) -> Any {
        if var v = value as? [String: Any], let t = template as? [String: Any] {
            for (k, tv) in t {
                if let existing = v[k], !(existing is NSNull) {
                    v[k] = deepMerge(existing, template: tv)
                } else {
                    v[k] = (tv is [Any]) ? [Any]() : tv
                }
            }
            return v
        }
        if let arr = value as? [Any], let t = template as? [Any], let first = t.first {
            return arr.map { deepMerge($0, template: first) }
        }
        return value
    }

    /// Generic safe load for list files: on a decode failure the file is set aside instead of being replaced.
    func loadListSafely<T: Codable>(_ type: T.Type, _ name: String) -> [T]? {
        guard store.data(name) != nil else { return nil }
        do { return try store.load([T].self, name) }
        catch {
            store.quarantine(name)
            settingsIssues.append("\(name).json couldn’t be read, so it was set aside (\(name).invalid-*.json) instead of being overwritten.")
            return nil
        }
    }
}
