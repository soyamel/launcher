import Foundation

// Only the provider set changes. The query, pins and selection use one session UI.
struct SessionScope: Equatable {
    let rawValue: String
    let provider: String?
    let name: String
    let sessionOnly: Bool
    private static let reserved: Set<String> = ["sc", "sa"]
    static let all = SessionScope(rawValue: "ss", provider: nil, name: "", sessionOnly: false)

    static func shortcuts(_ plugins: [SessionPlugin]) -> [Self] {
        let entries = plugins.compactMap { plugin -> Self? in
            guard plugin.manifest.command == "ss", let word = plugin.manifest.shortcut,
                  reserved.contains(word) else { return nil }
            return Self(rawValue: word, provider: plugin.key, name: plugin.manifest.name,
                        sessionOnly: plugin.supports("sessionOnly"))
        }
        // A duplicated shortcut must never silently address the wrong provider.
        return entries.filter { entry in
            entries.filter { $0.rawValue == entry.rawValue }.count == 1 &&
                !plugins.contains { $0.manifest.command == "messages" && $0.manifest.aliases?.contains(entry.rawValue) == true }
        }
    }

    static func parse(_ query: String, plugins: @autoclosure () -> [SessionPlugin]) -> Self? {
        let word = query.prefix { $0 != " " }.lowercased()
        if word == "ss" { return .all }
        guard reserved.contains(String(word)) else { return nil }
        return shortcuts(plugins()).first { $0.rawValue == word }
    }

    func accepts(_ plugin: SessionPlugin, latest: Bool) -> Bool {
        guard plugin.manifest.command == "ss" else { return false }
        if let provider { return provider == plugin.key }
        return !latest || !plugin.supports("sessionOnly")
    }
}
