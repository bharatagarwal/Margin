import SwiftUI
import UIKit

struct CodeBlockView: View {
    let language: String?
    let text: String
    let settings: ReaderSettings
    let theme: ReaderTheme
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text((language ?? "code").uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(theme.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copied ? theme.accent : theme.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, settings.isCompactWidth ? 12 : 14)
            .padding(.top, 9)
            .padding(.bottom, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(highlighted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, settings.isCompactWidth ? 12 : 14)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
            }
        }
        .background(theme.codeBackground)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.hairline, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var fontSize: CGFloat { max(12, min(settings.fontSize - 4.5, 15)) }

    private var highlighted: AttributedString {
        let palette = SyntaxPalette(theme: theme)
        let font = Font.system(size: fontSize, design: .monospaced)
        var result = AttributedString()
        for token in CodeTokenizer.tokenize(text, language: language) {
            var piece = AttributedString(token.text)
            piece.font = token.kind == .keyword ? font.weight(.semibold) : font
            if token.kind == .comment { piece.font = font.italic() }
            piece.foregroundColor = palette.color(for: token.kind)
            result.append(piece)
        }
        return result
    }
}

private struct SyntaxPalette {
    let theme: ReaderTheme

    func color(for kind: CodeTokenizer.Kind) -> Color {
        switch kind {
        case .plain: return theme.text
        case .keyword: return theme.accent
        case .string: return mix(theme.accent, theme.text, 0.5)
        case .number: return mix(theme.accent, theme.caption, 0.45)
        case .comment: return theme.secondary
        case .type: return mix(theme.accent, theme.heading, 0.35)
        }
    }

    private func mix(_ a: Color, _ b: Color, _ t: CGFloat) -> Color {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        UIColor(a).getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        UIColor(b).getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return Color(red: Double(ar * (1 - t) + br * t), green: Double(ag * (1 - t) + bg * t), blue: Double(ab * (1 - t) + bb * t))
    }
}

enum CodeTokenizer {
    enum Kind { case plain, keyword, string, number, comment, type }
    struct Token { let text: String; let kind: Kind }

    private struct Spec {
        let comment: String
        let string: String
        let keywords: Set<String>
        var extra: String? = nil
    }

    private static let numberPattern = #"0[xX][0-9a-fA-F_]+|\b\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#
    private static let cLikeComment = #"//[^\n]*|/\*[\s\S]*?\*/"#

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

    private static func spec(for language: String) -> Spec? {
        switch language {
        case "python", "py":
            return Spec(
                comment: #"#[^\n]*"#,
                string: #"[rbfRBF]{0,2}(?:"""[\s\S]*?"""|'''[\s\S]*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#,
                keywords: words("and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield True False None self print")
            )
        case "js", "javascript", "jsx", "ts", "typescript", "tsx":
            return Spec(
                comment: cLikeComment,
                string: #"`(?:\\.|[^`\\])*`|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"#,
                keywords: words("async await break case catch class const continue default delete do else export extends finally for from function if import in instanceof interface let new null of return static super switch this throw true false try type typeof undefined var void while yield")
            )
        case "swift":
            return Spec(
                comment: cLikeComment,
                string: #""""[\s\S]*?"""|"(?:\\.|[^"\\\n])*""#,
                keywords: words("actor as associatedtype async await break case catch class continue default defer do else enum extension false fileprivate for func guard if import in init inout internal is let nil open operator private protocol public repeat return self Self static struct subscript super switch throw throws true try typealias var where while")
            )
        case "bash", "sh", "shell", "zsh", "console":
            return Spec(
                comment: #"(?<![\w$])#[^\n]*"#,
                string: #""(?:\\.|[^"\\])*"|'[^']*'"#,
                keywords: words("if then else elif fi for while do done case esac in function return export local echo cd source set unset exit sudo git npm pip python python3 curl cat grep"),
                extra: #"\$\{[^}]*\}|\$\w+"#
            )
        case "json", "jsonc":
            return Spec(comment: cLikeComment, string: #""(?:\\.|[^"\\\n])*""#, keywords: words("true false null"))
        case "sql":
            return Spec(
                comment: #"--[^\n]*|/\*[\s\S]*?\*/"#,
                string: #"'(?:''|[^'])*'"#,
                keywords: words("select from where and or not in is null as join inner left right outer full on group by order having limit offset insert into values update set delete create table drop alter add index distinct union all case when then else end like between exists count sum avg min max with desc asc primary key foreign references")
            )
        case "java", "c", "cpp", "c++", "cs", "csharp", "go", "rust", "rs", "kotlin", "php":
            return Spec(
                comment: cLikeComment,
                string: #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"#,
                keywords: words("abstract break case catch class const continue default do else enum extends final finally fn for func go if impl implements import in interface let match mut new null package private protected pub public return static struct super switch this throw throws true false try type use var void while")
            )
        default:
            return nil
        }
    }

    static func tokenize(_ source: String, language: String?) -> [Token] {
        let lang = (language ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        guard let spec = spec(for: lang), source.count < 20_000 else { return [Token(text: source, kind: .plain)] }
        let caseInsensitive = lang == "sql"
        var pattern = "(\(spec.comment))|(\(spec.string))|(\(numberPattern))|(\\b[A-Za-z_][A-Za-z0-9_]*\\b)"
        if let extra = spec.extra { pattern += "|(\(extra))" }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [Token(text: source, kind: .plain)] }

        let ns = source as NSString
        var tokens: [Token] = []
        var cursor = 0
        regex.enumerateMatches(in: source, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            if match.range.location > cursor {
                tokens.append(Token(text: ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), kind: .plain))
            }
            let text = ns.substring(with: match.range)
            var kind = Kind.plain
            if match.range(at: 1).location != NSNotFound { kind = .comment }
            else if match.range(at: 2).location != NSNotFound { kind = .string }
            else if match.range(at: 3).location != NSNotFound { kind = .number }
            else if match.range(at: 4).location != NSNotFound {
                let word = caseInsensitive ? text.lowercased() : text
                if spec.keywords.contains(word) { kind = .keyword }
                else if let first = text.first, first.isUppercase, lang != "sql", text.count > 1 { kind = .type }
            } else if spec.extra != nil, match.numberOfRanges > 5, match.range(at: 5).location != NSNotFound { kind = .number }
            tokens.append(Token(text: text, kind: kind))
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length { tokens.append(Token(text: ns.substring(from: cursor), kind: .plain)) }
        return tokens
    }
}
