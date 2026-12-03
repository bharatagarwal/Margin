import Foundation

private let superscriptDigits: [Character: Character] = [
    "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
    "+": "⁺", "-": "⁻", "n": "ⁿ", "i": "ⁱ"
]

/// Inline markdown to SwiftUI AttributedString, converting `<sup>` and light math.
func inlineMarkdown(_ source: String) -> AttributedString {
    var text = InlineMath.replacing(in: source)
    if text.contains("<sup>") {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        if let re = try? NSRegularExpression(pattern: #"<sup>(.*?)</sup>"#) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                let inner = ns.substring(with: m.range(at: 1))
                out += inner.allSatisfy({ superscriptDigits[$0] != nil }) ? String(inner.map { superscriptDigits[$0]! }) : "^\(inner)"
                cursor = NSMaxRange(m.range)
            }
        }
        out += ns.substring(from: cursor)
        text = out
    }
    if let parsed = try? AttributedString(
        markdown: text,
        options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
        return parsed
    }
    return AttributedString(text)
}

enum InlineMath {
    private static let regex = try! NSRegularExpression(pattern: #"(?<![\\$])\$([^$\n]+?)\$(?!\d)"#)

    /// Replaces `$...$` spans that look like LaTeX (contain a backslash, `^` or `_`).
    static func replacing(in text: String) -> String {
        guard text.contains("$") else { return text }
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let inner = ns.substring(with: m.range(at: 1))
            guard inner.contains("\\") || inner.contains("^") || inner.contains("_") else { continue }
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += MathPretty.render(inner)
            cursor = NSMaxRange(m.range)
        }
        out += ns.substring(from: cursor)
        return out
    }
}

enum MathPretty {
    private static let symbols: [(String, String)] = [
        ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\epsilon", "ε"),
        ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"), ("\\sigma", "σ"),
        ("\\phi", "φ"), ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Sigma", "Σ"), ("\\sum", "∑"),
        ("\\prod", "∏"), ("\\int", "∫"), ("\\infty", "∞"), ("\\cdot", "·"), ("\\times", "×"),
        ("\\leq", "≤"), ("\\le", "≤"), ("\\geq", "≥"), ("\\ge", "≥"), ("\\neq", "≠"), ("\\ne", "≠"),
        ("\\approx", "≈"), ("\\in", "∈"), ("\\rightarrow", "→"), ("\\to", "→"), ("\\pm", "±"),
        ("\\log", "log"), ("\\ln", "ln"), ("\\max", "max"), ("\\min", "min"), ("\\left", ""),
        ("\\right", ""), ("\\quad", "  "), ("\\,", " "), ("\\;", " "), ("\\!", ""), ("\\ ", " "),
        ("\\{", "{"), ("\\}", "}"), ("\\%", "%"), ("\\&", "&"), ("\\|", "‖")
    ]
    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "i": "ᵢ", "j": "ⱼ", "k": "ₖ", "n": "ₙ", "+": "₊", "-": "₋", "=": "₌"
    ]

    static func render(_ latex: String) -> String {
        var s = latex
        let wrappers: [(String, String)] = [
            (#"\\(?:text|textbf|textit|mathrm|mathbf|mathit|operatorname|mathcal)\{([^{}]*)\}"#, "$1"),
            (#"\\sqrt\{([^{}]*)\}"#, "√($1)"),
            (#"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, "($1)/($2)")
        ]
        for _ in 0..<6 {
            var changed = false
            for (pattern, template) in wrappers {
                let before = s
                s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
                if s != before { changed = true }
            }
            if !changed { break }
        }
        // Longest symbol names first so \leq wins over \le.
        for (name, value) in symbols.sorted(by: { $0.0.count > $1.0.count }) {
            s = s.replacingOccurrences(of: name, with: value)
        }
        s = s.replacingOccurrences(of: #"\\hat\{([^{}]*)\}"#, with: "$1\u{0302}", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\bar\{([^{}]*)\}"#, with: "$1\u{0304}", options: .regularExpression)
        s = mapScripts(s, marker: "^", table: superscriptDigits)
        s = mapScripts(s, marker: "_", table: subscripts)
        s = s.replacingOccurrences(of: #"\\([A-Za-z]+)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        return s.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mapScripts(_ text: String, marker: Character, table: [Character: Character]) -> String {
        var out = ""
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            guard chars[i] == marker else { out.append(chars[i]); i += 1; continue }
            var group = ""
            var j = i + 1
            if j < chars.count, chars[j] == "{" {
                j += 1
                var depth = 1
                while j < chars.count {
                    if chars[j] == "{" { depth += 1 }
                    if chars[j] == "}" { depth -= 1; if depth == 0 { break } }
                    group.append(chars[j]); j += 1
                }
                j += 1
            } else if j < chars.count {
                group = String(chars[j]); j += 1
            }
            if !group.isEmpty, group.allSatisfy({ table[$0] != nil }) {
                out += String(group.map { table[$0]! })
            } else if !group.isEmpty {
                out += marker == "^" ? "^(\(group))" : "_\(group)"
            }
            i = j
        }
        chars = []
        return out
    }
}
