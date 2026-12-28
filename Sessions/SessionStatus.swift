import Foundation

// Presentation shared by the list and the four pinned cards. A question mark
// describes the text only. It never changes the provider's reported state.
struct SessionStatus {
    let state: String
    let unread: Bool
    let question: Bool

    init(_ row: SessionPlugin.Session, unread: Bool) {
        state = row.state ?? "Unknown"
        self.unread = unread && state == "Done"
        question = state == "Done" && row.endsInQuestion == true
    }

    var waiting: Bool { state == "Need input" || state == "Need approval" }
    var label: String {
        switch state {
        case "Need input": return "等你输入"
        case "Need approval": return "等你审批"
        case "Running": return "运行中"
        case "Queued": return "已排队"
        case "Done": return "已完成" + (unread ? " · 未读" : "") + (question ? " · 末尾问句" : "")
        case "Failed": return "失败"
        case "Stopped": return "已停止"
        case "Unknown": return "状态未知"
        default: return state
        }
    }

    var icon: String {
        switch state {
        case "Need input", "Need approval": return "🟡"
        case "Running": return "🔵"
        case "Failed": return "🔴"
        case "Done": return unread ? "🟣" : "🟢"
        default: return "⚪️"
        }
    }

    func matches(_ word: String, text: String) -> Bool {
        switch word.lowercased() {
        case "wait", "need", "待处理": return waiting
        case "run", "running", "运行中": return state == "Running"
        case "unread", "未读": return unread
        case "done", "已完成": return state == "Done"
        case "?", "？", "问句": return question
        default: return text.localizedCaseInsensitiveContains(word) || label.contains(word)
        }
    }
}
