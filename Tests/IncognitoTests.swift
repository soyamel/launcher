
extension AppDelegate {
    func checkSearchCommands() {
        buildPanel()
        let term = "C++ 中文 & #1? \"quote\" % \\"
        for prefix in ["ggi", "/ggi", "GGI"] {
            update(query: prefix + " ")
            precondition(items.count == 1 && items[0].title == "Google 无痕搜索" && !items[0].opensApp)
            update(query: prefix + "   " + term)
            precondition(items.count == 1 && items[0].title == "Google 无痕搜索：" + term && items[0].opensApp)
        }
        for prefix in ["gg", "/gg"] {
            update(query: prefix + " example")
            precondition(items.count == 1 && items[0].title == "Google 搜索：example")
        }
        update(query: "/help ggi")
        precondition(items.count == 1 && items[0].title == "ggi <keyword>")
        precondition(Self.incognitoSearchScript("") == nil)
        let script = Self.incognitoSearchScript(term)!
        let check = script.range(of: "if (mode of privateWindow) is not \"incognito\" then return false")!
        let navigation = script.range(of: "set URL of active tab of privateWindow")!
        precondition(check.upperBound < navigation.lowerBound)
        let query = script.components(separatedBy: "search?q=")[1].prefix { $0 != "\"" }
        precondition(query.removingPercentEncoding == term)
        precondition(!query.contains("+") && !query.contains("&") && !query.contains("#"))

        // Check the installed Chrome dictionary without opening a window or sending a search.
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil {
            var error: NSDictionary?
            guard NSAppleScript(source: script)?.compileAndReturnError(&error) == true else {
                fatalError("Chrome AppleScript compilation failed: \(String(describing: error))")
            }
            print("PASS: Chrome AppleScript compilation")
        }
        print("PASS: gg, ggi, slash aliases, help, mode guard and keyword encoding")
    }
}

@main
enum IncognitoTests {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        AppDelegate().checkSearchCommands()
    }
}
