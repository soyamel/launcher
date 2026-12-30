import Foundation

// The search bar sees every prefix of an expression. NSExpression(format:)
// raises an Objective-C exception on partial input such as "12+".
struct Calculator {
    private var input: Substring

    static func evaluate(_ text: String) -> String? {
        guard text.utf8.count <= 4096, text.count >= 3,
              text.contains(where: { "+-*/%".contains($0) }) else { return nil }
        var parser = Calculator(input: text[...])
        guard let value = parser.expression(), parser.input.isEmpty else { return nil }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%g", value)
    }

    private mutating func skipSpaces() {
        input = input.drop(while: { $0 == " " })
    }

    private mutating func expression(minimum: Int = 0, depth: Int = 0) -> Double? {
        guard depth < 64 else { return nil }
        skipSpaces()
        var value: Double
        if input.first == "(" {
            input.removeFirst()
            guard let nested = expression(depth: depth + 1), input.first == ")" else { return nil }
            input.removeFirst()
            value = nested
        } else if input.first == "-" || input.first == "+" {
            let sign = input.removeFirst()
            guard let number = expression(minimum: 3, depth: depth + 1) else { return nil }
            value = sign == "-" ? -number : number
        } else {
            let token = input.prefix { $0.isNumber || $0 == "." }
            guard let number = Double(token), number.isFinite else { return nil }
            input = input[token.endIndex...]
            value = number
        }
        while true {
            skipSpaces()
            guard let op = input.first, "+-*/%".contains(op) else { return value }
            let power = input.hasPrefix("**")
            let priority = power ? 3 : (op == "+" || op == "-" ? 1 : 2)
            guard priority >= minimum else { return value }
            input.removeFirst(power ? 2 : 1)
            guard let rhs = expression(minimum: power ? priority : priority + 1, depth: depth + 1) else { return nil }
            switch op {
            case "+": value += rhs
            case "-": value -= rhs
            case "/": value /= rhs
            case "%": value = value / 100 * rhs  // 5%80 means five percent of 80.
            default: value = power ? pow(value, rhs) : value * rhs
            }
            guard value.isFinite else { return nil }
        }
    }
}
