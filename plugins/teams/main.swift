import AppKit
import Security

typealias Object = [String: Any]
enum Failure: Error { case signIn, denied, temporarilyUnavailable, invalid, keychain }

struct Credential: Codable {
    let token: String
    let expires: Date

    private static var item: Object {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.johnzhang.launcher.Teams",
         kSecAttrAccount as String: "graph.chat.read"]
    }
    static func load() throws -> Credential {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw Failure.signIn }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure.keychain }
        let credential = try JSONDecoder().decode(Self.self, from: data)
        guard credential.expires > Date() else { try clear(); throw Failure.signIn }
        return credential
    }
    static func clear() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
    }
    func save() throws {
        var entry = Self.item
        entry[kSecValueData as String] = try JSONEncoder().encode(self)
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try Self.clear()
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
    }
}

let network = URLSession(configuration: .ephemeral)
func request(_ url: URL, token: String? = nil, form: [String: String]? = nil) async throws -> Object {
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7)
    if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    if let form {
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = form.map { key, value in key + "=" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
        req.httpBody = Data(body.joined(separator: "&").utf8)
    }
    let (data, response) = try await network.data(for: req)
    guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
    switch http.statusCode {
    case 200: break
    case 400 where form != nil: break
    case 401: throw Failure.signIn
    case 403: throw Failure.denied
    case 429: throw Failure.temporarilyUnavailable
    default: throw Failure.invalid
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? Object else { throw Failure.invalid }
    return json
}

// Render plain text only. Do not load remote images, HTML documents or attachment URLs.
func text(_ message: Object) -> String {
    let body = message["body"] as? Object
    var value = body?["content"] as? String ?? ""
    if (body?["contentType"] as? String)?.lowercased() == "html" {
        value = value.replacingOccurrences(of: "(?i)<(?:br\\s*/?|/p|/div|/li)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        for (entity, literal) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: entity, with: literal)
        }
    }
    value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { return "" }
    let from = message["from"] as? Object
    let user = from?["user"] as? Object
    guard let author = user?["displayName"] as? String, !author.isEmpty else { return value }
    return author + " · " + value
}

func chat(_ row: Object) -> Chat? {
    guard let id = row["id"] as? String, !id.isEmpty else { return nil }
    let names = (row["members"] as? [Object] ?? []).compactMap { $0["displayName"] as? String }.joined(separator: ", ")
    let topic = row["topic"] as? String ?? ""
    let title = topic.isEmpty ? names : topic + (names.isEmpty ? "" : " · " + names)
    let summary = text(row["lastMessagePreview"] as? Object ?? [:])
    let url = (row["webUrl"] as? String).flatMap { URL(string: $0) }
    let valid = url?.scheme == "https" && ["teams.microsoft.com","teams.cloud.microsoft"].contains(url?.host ?? "")
    let fallback = URL(string: "https://teams.microsoft.com/l/chat/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + "/conversations")
    return Chat(id: id, title: title.isEmpty ? "Teams chat" : title,
                subtitle: summary.isEmpty ? "Teams" : String(summary.prefix(180)), url: valid ? url : fallback)
}

func messages(_ rows: [Object]) -> [String] {
    rows.prefix(10).reversed().map(text).filter { !$0.isEmpty }
}

func read(_ operation: String) async throws -> ChatResult {
    let credential = try Credential.load()
    let url: URL
    if operation == "contacts" {
        url = URL(string: "https://graph.microsoft.com/v1.0/me/chats?$top=50&$expand=members,lastMessagePreview&$orderby=lastMessagePreview/createdDateTime%20desc")!
    } else {
        let input = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard let id = input.ids.first, !id.isEmpty, id.contains(":"),
              let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let endpoint = URL(string: "https://graph.microsoft.com/v1.0/chats/" + encoded + "/messages?$top=10&$orderby=createdDateTime%20desc") else { throw Failure.invalid }
        url = endpoint
    }
    let result = try await request(url, token: credential.token)
    guard let rows = result["value"] as? [Object] else { throw Failure.invalid }
    if operation == "contacts" { return ChatResult(chats: rows.compactMap(chat)) }
    return ChatResult(messages: messages(rows))
}

@MainActor func alert(_ title: String, _ info: String, _ primary: String = "OK", input: NSTextField? = nil) -> Bool {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate(ignoringOtherApps: true)
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = info
    if let input {
        dialog.accessoryView = input
        dialog.window.initialFirstResponder = input
    }
    dialog.addButton(withTitle: primary)
    if primary != "OK" { dialog.addButton(withTitle: "Cancel") }
    return dialog.runModal() == .alertFirstButtonReturn
}

@MainActor func setup() async throws {
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
    field.placeholderString = "Client ID or Tenant ID / Client ID"
    guard alert("Teams · Read chats", "Enter the public client ID approved by your organization. For single-tenant apps, enter both GUIDs separated by /. Never enter a password or client secret.", "Continue", input: field) else { return }
    let ids = field.stringValue.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
    guard (1...2).contains(ids.count), ids.allSatisfy({ UUID(uuidString: $0) != nil }), let client = ids.last else { throw Failure.invalid }
    let tenant = ids.count == 2 ? ids[0] : "organizations"
    let base = URL(string: "https://login.microsoftonline.com/" + tenant + "/oauth2/v2.0/")!
    let challenge = try await request(base.appendingPathComponent("devicecode"), form: ["client_id":client,"scope":"https://graph.microsoft.com/Chat.Read"])
    guard let code = challenge["user_code"] as? String, let device = challenge["device_code"] as? String,
          let location = challenge["verification_uri"] as? String, let site = URL(string: location),
          site.scheme == "https", ["microsoft.com","www.microsoft.com","login.microsoftonline.com","aka.ms"].contains(site.host ?? "") else { throw Failure.denied }
    let interval = max(5,challenge["interval"] as? Int ?? 5)
    let deadline = Date().addingTimeInterval(TimeInterval(challenge["expires_in"] as? Int ?? 900))
    guard alert("Microsoft sign-in code · " + code, "On the Microsoft page, enter this code only for the approved Teams reader you just requested. Verify the app and permissions.", "Open Microsoft") else { return }
    guard NSWorkspace.shared.open(site) else { throw Failure.invalid }
    guard alert("Teams · " + code, "Complete sign-in in your browser. Then return here and press Continue.", "Continue") else { return }
    while Date() < deadline {
        let result = try await request(base.appendingPathComponent("token"), form: ["client_id":client,"device_code":device,"grant_type":"urn:ietf:params:oauth:grant-type:device_code"])
        if result["error"] as? String == "authorization_pending" {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            continue
        }
        guard let token = result["access_token"] as? String, let seconds = result["expires_in"] as? Int else { throw Failure.denied }
        try Credential(token: token, expires: Date().addingTimeInterval(TimeInterval(seconds - 30))).save()
        _ = alert("Teams connected", "Open Spark and type tm. Use tm /logout to clear the local token.")
        return
    }
    throw Failure.signIn
}

#if !FIXTURE
let operation = CommandLine.arguments.dropFirst().first ?? "list"
do {
    switch operation {
    case "contacts","messages": try emit(try await read(operation))
    case "setup": try await setup()
    case "logout":
        try Credential.clear()
        _ = alert("Teams", "Local sign-in removed.")
    default: try emit([Chat]())
    }
} catch {
    let result: ChatResult
    switch error {
    case Failure.signIn: result = ChatResult(notice: "Sign in to Teams · Return", setup: true)
    case Failure.denied: result = ChatResult(notice: "Check Entra client ID, device login and Chat.Read consent.", setup: true)
    case Failure.temporarilyUnavailable: result = ChatResult(notice: "Teams rate limit. Try again later.")
    case Failure.keychain: result = ChatResult(notice: "Cannot access the Teams sign-in in Keychain.")
    default: result = ChatResult(notice: "Check network, organization and Teams client settings.", setup: true)
    }
    if operation == "setup" || operation == "logout" { _ = alert("Teams", result.notice ?? "Try again.") }
    else { try? emit(result) }
}
#endif
