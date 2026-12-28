import Foundation

// Append-only. An old shortcut must never point to a different conversation
// after a refresh, a plugin change, or a relaunch.
final class SessionNumbers {
    private let defaults: UserDefaults
    private let preference = "sessions.numberedIDs"
    private var keys: [SessionID]
    private var numbers: [SessionID: Int] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        keys = defaults.data(forKey: preference).flatMap {
            try? JSONDecoder().decode([SessionID].self, from: $0)
        } ?? []
        for (index, key) in keys.enumerated() { numbers[key] = index + 1 }
    }

    func register(_ ordered: [SessionID]) {
        let previous = keys.count
        for key in ordered where numbers[key] == nil {
            keys.append(key)
            numbers[key] = keys.count
        }
        if previous != keys.count, let data = try? JSONEncoder().encode(keys) {
            defaults.set(data, forKey: preference)
        }
    }

    subscript(key: SessionID) -> Int? { numbers[key] }
}

struct SessionPreview {
    let arguments: [String]

    private init(arguments: [String]) { self.arguments = arguments }

    func resolvingAliases(_ lookup: (String) -> Int?) -> Self {
        Self(arguments: arguments.map { lookup($0).map(String.init) ?? $0 })
    }

    init?(_ query: String) {
        let parts = query.split(whereSeparator: { $0.isWhitespace })
        guard let first = parts.first, ["p", "pre", "prev", "preview", "prive"].contains(first.lowercased()) else { return nil }
        arguments = parts.dropFirst().map(String.init)
    }

    struct Index {
        let rows: [Item]
        let available: [Int: SessionID]
    }

    enum Selection {
        case current
        case group([SessionID?])
        case invalid(String)
    }

    func partialSelection(_ available: [Int: SessionID]) -> [SessionID?] {
        var seen = Set<SessionID>()
        return arguments.prefix(4).map { word in
            guard let number = Self.number(word), let key = available[number],
                  seen.insert(key).inserted else { return nil }
            return key
        }
    }

    private static func number(_ word: String) -> Int? {
        let digits = word.hasPrefix("#") ? String(word.dropFirst()) : word
        guard digits.allSatisfy({ $0.isNumber }), let n = Int(digits), n > 0 else { return nil }
        return n
    }

    func resolve(_ available: [Int: SessionID]) -> Selection {
        guard !arguments.isEmpty else { return .current }
        guard arguments.count <= 4 else { return .invalid("最多选四个对话") }
        var group: [SessionID] = []
        for word in arguments {
            guard let number = Self.number(word) else {
                return .invalid("请用空格分隔对话编号")
            }
            guard let key = available[number] else { return .invalid("当前列表中没有 #\(number)") }
            guard !group.contains(key) else { return .invalid("重复编号 #\(number)") }
            group.append(key)
        }
        return .group(group)
    }
}
