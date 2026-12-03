import XCTest
@testable import NativeReader

final class InlineTextTests: XCTestCase {
    private func plain(_ markdown: String, _ labels: Set<String> = []) -> String {
        InlineText.plainString(markdown: markdown, footnoteLabels: labels)
    }

    func testInlineMarkdownIsStripped() {
        XCTAssertEqual(plain("Plain **bold** and *italic* text"), "Plain bold and italic text")
        XCTAssertEqual(plain("See [the docs](https://example.com) now"), "See the docs now")
        XCTAssertEqual(plain("Code `a*b` end"), "Code a*b end")
        XCTAssertEqual(plain("Esc \\*not\\* bold"), "Esc *not* bold")
        XCTAssertEqual(plain(""), "")
    }

    func testInlineMathIsPrettified() {
        XCTAssertEqual(plain("Area $x^2$ grows"), "Area x² grows")
        XCTAssertEqual(plain("Greek $\\alpha_1 \\leq \\beta$ here"), "Greek α₁ ≤ β here")
        // Dollar amounts aren't math.
        XCTAssertEqual(plain("Price is $5 and $6 today"), "Price is $5 and $6 today")
    }

    func testSupBecomesMarker() {
        let parsed = InlineText.parse(markdown: "E = mc<sup>2</sup>!", footnoteLabels: [])
        XCTAssertEqual(parsed.text.string, "E = mc2!")
        XCTAssertEqual(parsed.markers, [InlineText.Marker(range: NSRange(location: 6, length: 1), isFootnote: false)])
    }

    func testKnownFootnoteRefsBecomeMarkers() {
        let parsed = InlineText.parse(markdown: "A claim[^1] and another[^2].", footnoteLabels: ["1", "2"])
        XCTAssertEqual(parsed.text.string, "A claim1 and another2.")
        XCTAssertEqual(parsed.markers, [
            InlineText.Marker(range: NSRange(location: 7, length: 1), isFootnote: true),
            InlineText.Marker(range: NSRange(location: 20, length: 1), isFootnote: true)
        ])
        // Unknown labels (or no labels at all) are left as written.
        XCTAssertEqual(plain("A claim[^9] here", ["1"]), "A claim[^9] here")
        XCTAssertEqual(plain("A claim[^1] here"), "A claim[^1] here")
    }

    func testMixedMarkersUseUTF16OffsetsOfFinalString() {
        let parsed = InlineText.parse(markdown: "**Bold** claim[^1] with <sup>th</sup> and $n^2$", footnoteLabels: ["1"])
        XCTAssertEqual(parsed.text.string, "Bold claim1 with th and n²")
        XCTAssertEqual(parsed.markers, [
            InlineText.Marker(range: NSRange(location: 10, length: 1), isFootnote: true),
            InlineText.Marker(range: NSRange(location: 17, length: 2), isFootnote: false)
        ])
        let ns = parsed.text.string as NSString
        XCTAssertEqual(ns.substring(with: parsed.markers[0].range), "1")
        XCTAssertEqual(ns.substring(with: parsed.markers[1].range), "th")
    }

    func testSupWrappedFootnoteRefIsOneMarker() {
        let parsed = InlineText.parse(markdown: "A claim<sup>[^1]</sup> and E = mc<sup>2</sup>.", footnoteLabels: ["1"])
        XCTAssertEqual(parsed.text.string, "A claim1 and E = mc2.")
        XCTAssertEqual(parsed.markers, [
            InlineText.Marker(range: NSRange(location: 7, length: 1), isFootnote: true),
            InlineText.Marker(range: NSRange(location: 19, length: 1), isFootnote: false)
        ])

        let mixed = InlineText.parse(markdown: "x<sup>a[^n2]</sup> y[^1]", footnoteLabels: ["1", "n2"])
        XCTAssertEqual(mixed.text.string, "xan2 y1")
        XCTAssertEqual(mixed.markers, [
            InlineText.Marker(range: NSRange(location: 2, length: 2), isFootnote: true),
            InlineText.Marker(range: NSRange(location: 6, length: 1), isFootnote: true)
        ])
        for s in [parsed.text.string, mixed.text.string] {
            XCTAssertFalse(s.unicodeScalars.contains { (0xE000...0xE003).contains($0.value) }, s)
        }
    }
}
