import Foundation

// Rollouts are scanned newest first. For asynchronous prompts, a tool result
// acknowledges delivery only. The user's answer arrives as a separate message.
struct PendingQuestions {
    private var answered: [String: Set<Int>] = [:]
    private var completed = Set<String>()
    private var accepted = Set<String>()
    private(set) var pending: String?

    mutating func visit(_ payload: [String: Any]) {
        guard pending == nil, let type = payload["type"] as? String else { return }
        if type == "message", payload["role"] as? String == "user",
           let parts = payload["content"] as? [[String: Any]] {
            for part in parts {
                guard let text = part["text"] as? String,
                      text.hasPrefix("<send_user_message_question_reply>"),
                      let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start <= end,
                      let rows = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [[String: Any]]
                else { continue }
                for row in rows {
                    guard let key = row["questionItemId"] as? String,
                          let parts = try? JSONSerialization.jsonObject(with: Data(key.utf8)) as? [Any],
                          parts.count == 3, parts[0] as? String == "request_user_input_async",
                          let call = parts[1] as? String, let index = parts[2] as? Int else { continue }
                    answered[call, default: []].insert(index)
                }
            }
            return
        }
        guard let id = payload["call_id"] as? String else { return }
        if type == "function_call_output" {
            completed.insert(id)
            if let output = payload["output"] as? String, output.utf8.count < 1024,
               let result = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
               result["accepted"] as? Bool == true { accepted.insert(id) }
            return
        }
        guard type == "function_call", let name = payload["name"] as? String,
              (name == "request_user_input_async" && accepted.contains(id)) ||
              (name == "request_user_input" && !completed.contains(id)),
              let args = payload["arguments"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any],
              let questions = object["questions"] as? [[String: Any]] else { return }
        for (i, question) in questions.enumerated() where answered[id]?.contains(i) != true {
            if let text = (question["title"] ?? question["question"]) as? String, !text.isEmpty {
                pending = String(text.prefix(1200))
                break
            }
        }
    }
}
