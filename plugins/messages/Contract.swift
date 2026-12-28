import Foundation

struct Chat: Codable {
    let id: String
    let title: String
    let subtitle: String
    var url: URL?
}

struct ChatResult: Codable {
    var chats: [Chat] = []
    var messages: [String] = []
    var notice: String?
    var setup: Bool = false
    var sent: Bool?
    var sides: [String]?
    var replyHint: String?
    var instance: String?
    var hidden: Bool?
}

struct Request: Decodable {
    let ids: [String]
    let message: String?
}

func emit<T: Encodable>(_ value: T) throws {
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(value))
}
