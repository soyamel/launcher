import Foundation
import CoreGraphics

@main
enum LayoutTests {
    static func reject<T>(_ body: () throws -> T) {
        do { _ = try body(); fatalError("Unexpectedly accepted invalid layout") }
        catch is LayoutError {} catch is AIError {} catch { fatalError("Unexpected error: \(error)") }
    }

    static func result(data: Data, status: Int) throws -> LayoutTemplate {
        try LayoutAI.result(text: AIResponse.content(data: data, status: status))
    }

    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let url = dir.appendingPathComponent("layouts.json")
        let empty = try LayoutFile.read(url)
        precondition(empty.data == nil)
        let sample = LayoutTemplate.example
        let data = try JSONEncoder().encode(sample)
        let json = String(decoding: data, as: UTF8.self)
        let reply = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "```json\n\(json)\n```"]]]])
        let parsed = try result(data: reply, status: 200)
        precondition(parsed == sample)
        // Any interruption before the last byte must leave the draft untouched.
        for cut in 0..<reply.count {
            reject { try result(data: reply.prefix(cut), status: 200) }
        }
        for code in [400, 401, 429, 500, 503] {
            reject { try result(data: reply, status: code) }
        }
        let valid = try JSONEncoder().encode([sample])
        for cut in 0..<valid.count {
            reject { try LayoutFile(data: valid.prefix(cut)).templates() }
        }
        print("PASS: \(reply.count + valid.count) truncated layout files and AI responses")
        let apps = LayoutAppContext(installed: [" Finder ", "finder", "Code-2", "终端", "", "/private/test.app"],
                                    running: ["Finder", "finder", "Local Build"])
        precondition(apps.runningApps == ["Finder", "Local Build"])
        precondition(apps.otherInstalledApps == ["Code-2", "终端"])
        let prompt = try LayoutAI.instructions(current: sample, name: "work", screens: 2, apps: apps)
        precondition(prompt.contains("work") && prompt.contains("Visual Studio Code"))
        precondition(prompt.contains("Code-2") && prompt.contains("Local Build") && !prompt.contains("test.app"))
        reject { try result(data: reply, status: 403) }
        reject { try result(data: data, status: 200) }
        let area = CGRect(x: -1000, y: 10, width: 1000, height: 600)
        precondition(sample.layout[1].frame(in: area) == CGRect(x: -400, y: 310, width: 400, height: 300))
        precondition(sample.layout[2].frame(in: area) == CGRect(x: -400, y: 10, width: 400, height: 300))

        let first = try empty.merging(sample, at: nil)
        try first.save(to: url, replacing: empty)
        var second = sample
        second.name = "DEV"
        reject { try first.merging(second, at: nil) }
        second.name = "review"
        second.layout[0].app = "Finder"
        let added = try first.merging(second, at: nil)
        try added.save(to: url, replacing: first)
        second.layout.removeLast()
        let edited = try added.merging(second, at: 1)
        let list = try edited.templates()
        precondition(list == [sample, second])
        reject { try edited.save(to: url, replacing: first) }
        reject { try LayoutFile(data: Data("{}".utf8)).save(to: url, replacing: added) }
        reject { try LayoutTemplate(name: "empty", layout: []).validate() }
        for slot in [
            LayoutSlot(app: "A", x: 0.5, y: 0, w: 0.6, h: 1, screen: nil),
            LayoutSlot(app: "A", x: 0, y: 0, w: 0, h: 1, screen: 0),
            LayoutSlot(app: "A", x: 0, y: 0, w: 1, h: 1, screen: -1),
            LayoutSlot(app: " ", x: 0, y: 0, w: 1, h: 1, screen: nil)
        ] {
            reject { try LayoutTemplate(name: "bad", layout: [slot]).validate() }
        }
        let unchanged = try LayoutFile.read(url)
        precondition(unchanged.data == added.data)
        print("PASS: response parsing, geometry, validation, append, update and conflict protection")
    }
}
