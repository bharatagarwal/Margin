import XCTest
@testable import NativeReader

// Tests for the importer's parsers: ZipArchive, EPUBPath, XHTMLConverter, the
// Markdown/plain-text splitters, EPUBConverter and BookConverter end to end.
// Fixtures are built in code (a minimal ZIP writer below), so nothing is read from disk.

// MARK: - Fixture helpers

/// Minimal ZIP writer: stored or raw-deflate entries, central directory, EOCD.
private struct TestZip {
    struct Item { var name: String; var data: Data; var deflate: Bool; var methodOverride: UInt16? = nil }
    var items: [Item] = []

    mutating func add(_ name: String, _ text: String, deflate: Bool = false) {
        items.append(Item(name: name, data: Data(text.utf8), deflate: deflate))
    }

    mutating func add(_ name: String, data: Data, deflate: Bool = false, method: UInt16? = nil) {
        items.append(Item(name: name, data: data, deflate: deflate, methodOverride: method))
    }

    static func rawDeflate(_ d: Data) -> Data {
        // NSData's .zlib algorithm emits raw DEFLATE (RFC 1951), which is what ZIP method 8 stores.
        // swiftlint:disable:next force_try
        try! (d as NSData).compressed(using: .zlib) as Data
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        }
        return ~c
    }

    func build() -> Data {
        var out = Data()
        var central = Data()
        for item in items {
            let name = Data(item.name.utf8)
            let payload = item.deflate ? Self.rawDeflate(item.data) : item.data
            let method: UInt16 = item.methodOverride ?? (item.deflate ? 8 : 0)
            let crc = Self.crc32(item.data)
            let offset = UInt32(out.count)

            out.le32(0x0403_4b50); out.le16(20); out.le16(0x0800); out.le16(method)
            out.le16(0); out.le16(0); out.le32(crc)
            out.le32(UInt32(payload.count)); out.le32(UInt32(item.data.count))
            out.le16(UInt16(name.count)); out.le16(0)
            out.append(name); out.append(payload)

            central.le32(0x0201_4b50); central.le16(20); central.le16(20); central.le16(0x0800); central.le16(method)
            central.le16(0); central.le16(0); central.le32(crc)
            central.le32(UInt32(payload.count)); central.le32(UInt32(item.data.count))
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0)
            central.le16(0); central.le16(0); central.le32(0); central.le32(offset)
            central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le32(0x0605_4b50); out.le16(0); out.le16(0)
        out.le16(UInt16(items.count)); out.le16(UInt16(items.count))
        out.le32(UInt32(central.count)); out.le32(cdOffset); out.le16(0)
        return out
    }
}

private extension Data {
    mutating func le16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func le32(_ v: UInt32) { le16(UInt16(v & 0xFFFF)); le16(UInt16(v >> 16)) }
    mutating func patch32(at o: Int, _ v: UInt32) {
        for k in 0..<4 { self[startIndex + o + k] = UInt8((v >> (8 * UInt32(k))) & 0xFF) }
    }
    func read32(at o: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + o + $1]) << (8 * UInt32($1)) }
    }
}

private enum XHTML {
    static func doc(_ body: String, head: String = "<title>Ignored title</title>") -> Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head>\(head)</head>
        <body>\(body)</body>
        </html>
        """.utf8)
    }
}

final class DocumentImportTests: XCTestCase {

    // MARK: Converter helpers

    private static let docPath = "OEBPS/text/ch1.xhtml"

    /// Image resolver that maps any zip path to images/<slug>.<ext> and records the request.
    private final class ImageLog {
        var requested: [String] = []
        func resolve(_ p: String) -> String? {
            requested.append(p)
            let file = (p as NSString).lastPathComponent
            let ext = (file as NSString).pathExtension
            return "images/\(ImportText.slug((file as NSString).deletingPathExtension)).\(ext)"
        }
    }

    private func convert(_ body: String, docPath: String = DocumentImportTests.docPath,
                         images: ImageLog = ImageLog()) -> XHTMLConverter {
        let conv = XHTMLConverter(docPath: docPath) { images.resolve($0) }
        conv.convert(XHTML.doc(body))
        return conv
    }

    private func convertRaw(_ raw: String, images: ImageLog = ImageLog()) -> XHTMLConverter {
        let conv = XHTMLConverter(docPath: Self.docPath) { images.resolve($0) }
        conv.convert(Data(raw.utf8))
        return conv
    }

    private func texts(_ c: XHTMLConverter) -> [String] { c.blocks.map(\.text) }

    /// Chapter markdown as EPUBConverter would emit it (title "T", no heading de-duplication match).
    private func rendered(_ c: XHTMLConverter, title: String = "T") -> String {
        EPUBConverter.render(title, c.blocks, refs: c.refs, defs: c.footnoteDefs)
    }

    // MARK: - ZipArchive

    func testZipStoredEntriesWithSubfolders() throws {
        var z = TestZip()
        z.add("mimetype", "application/epub+zip")
        z.add("META-INF/container.xml", "<container/>")
        z.add("OEBPS/text/deep/ch1.xhtml", "<p>héllo</p>")
        let zip = try ZipArchive(data: z.build())

        XCTAssertEqual(Set(zip.entries.keys), ["mimetype", "META-INF/container.xml", "OEBPS/text/deep/ch1.xhtml"])
        XCTAssertEqual(zip.entries["mimetype"]?.method, 0)
        XCTAssertEqual(try zip.read("mimetype"), Data("application/epub+zip".utf8))
        XCTAssertEqual(String(data: try zip.read("OEBPS/text/deep/ch1.xhtml"), encoding: .utf8), "<p>héllo</p>")
    }

    func testZipDeflatedEntryRoundTrips() throws {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 400)
        var z = TestZip()
        z.add("OEBPS/ch.xhtml", text, deflate: true)
        z.add("OEBPS/empty.txt", "", deflate: true)
        let zip = try ZipArchive(data: z.build())

        let e = try XCTUnwrap(zip.entries["OEBPS/ch.xhtml"])
        XCTAssertEqual(e.method, 8)
        XCTAssertLessThan(e.compSize, e.size, "fixture should actually be compressed")
        XCTAssertEqual(String(data: try zip.read("OEBPS/ch.xhtml"), encoding: .utf8), text)
        XCTAssertEqual(try zip.read("OEBPS/empty.txt"), Data())
    }

    func testZipDeflatedBinaryRoundTrips() throws {
        var rng = SplitMix64(seed: 42)
        let bytes = Data((0..<5000).map { _ in UInt8(rng.int(in: 0...15)) })
        var z = TestZip()
        z.add("img/a.bin", data: bytes, deflate: true)
        XCTAssertEqual(try ZipArchive(data: z.build()).read("img/a.bin"), bytes)
    }

    func testZipDirectoryEntryReadsEmpty() throws {
        var z = TestZip()
        z.add("OEBPS/", "")
        z.add("OEBPS/a.txt", "a")
        let zip = try ZipArchive(data: z.build())
        XCTAssertTrue(zip.has("OEBPS/"))
        XCTAssertEqual(try zip.read("OEBPS/"), Data())
        XCTAssertEqual(try zip.read("OEBPS/a.txt"), Data("a".utf8))
    }

    func testZipLookupIsCaseInsensitiveAndPercentDecoding() throws {
        var z = TestZip()
        z.add("META-INF/container.xml", "c")
        z.add("OEBPS/My Chapter.xhtml", "m")
        let zip = try ZipArchive(data: z.build())
        XCTAssertTrue(zip.has("meta-inf/CONTAINER.xml"))
        XCTAssertTrue(zip.has("OEBPS/My%20Chapter.xhtml"))
        XCTAssertTrue(zip.has("oebps/my%20chapter.xhtml"))
        XCTAssertEqual(try zip.read("OEBPS/My%20Chapter.xhtml"), Data("m".utf8))
        XCTAssertFalse(zip.has("OEBPS/missing.xhtml"))
        XCTAssertThrowsError(try zip.read("OEBPS/missing.xhtml"))
    }

    func testZipWorksOnDataSliceWithNonZeroStartIndex() throws {
        var z = TestZip()
        z.add("a.txt", "alpha")
        z.add("b.txt", "beta beta beta beta beta", deflate: true)
        var padded = Data(repeating: 0xAB, count: 7)
        padded.append(z.build())
        let slice = padded[7...]
        XCTAssertNotEqual(slice.startIndex, 0)
        let zip = try ZipArchive(data: slice)
        XCTAssertEqual(try zip.read("a.txt"), Data("alpha".utf8))
        XCTAssertEqual(try zip.read("b.txt"), Data("beta beta beta beta beta".utf8))
    }

    func testZipRejectsTinyEmptyAndGarbageInput() {
        XCTAssertThrowsError(try ZipArchive(data: Data()))
        XCTAssertThrowsError(try ZipArchive(data: Data([0x50, 0x4b, 0x05, 0x06])))
        var emptyZip = Data(); emptyZip.le32(0x0605_4b50)
        emptyZip.append(Data(count: 18))
        XCTAssertThrowsError(try ZipArchive(data: emptyZip), "22-byte empty archive")
        var rng = SplitMix64(seed: 7)
        for size in [23, 100, 1000, 70_000] {
            let junk = Data((0..<size).map { _ in UInt8(rng.int(in: 0...255)) })
            XCTAssertThrowsError(try ZipArchive(data: junk), "garbage of \(size) bytes")
        }
    }

    func testZipEveryTruncationThrowsInsteadOfCrashing() throws {
        var z = TestZip()
        z.add("META-INF/container.xml", "<container/>")
        z.add("OEBPS/ch.xhtml", String(repeating: "words ", count: 50), deflate: true)
        let full = z.build()
        for len in 0..<full.count {
            XCTAssertThrowsError(try ZipArchive(data: full.prefix(len)), "prefix \(len)")
        }
    }

    func testZipCorruptDeflateStreamThrows() throws {
        var z = TestZip()
        z.add("a.txt", String(repeating: "abc", count: 100), deflate: true)
        var data = z.build()
        let e = try XCTUnwrap(try ZipArchive(data: data).entries["a.txt"])
        let payloadStart = e.offset + 30 + "a.txt".utf8.count
        for k in 0..<e.compSize { data[payloadStart + k] = 0xFF }   // BTYPE=11: reserved, invalid
        XCTAssertThrowsError(try ZipArchive(data: data).read("a.txt"))
    }

    func testZipDeclaredSizeLargerThanStreamThrows() throws {
        var z = TestZip()
        z.add("a.txt", String(repeating: "abc", count: 100), deflate: true)
        var data = z.build()
        let cd = Int(data.read32(at: data.count - 22 + 16))
        data.patch32(at: cd + 24, 300 + 50)   // uncompressed size in the central directory
        XCTAssertThrowsError(try ZipArchive(data: data).read("a.txt"))
    }

    func testZipOutOfBoundsOffsetsThrow() throws {
        var z = TestZip()
        z.add("a.txt", "alpha")
        let good = z.build()

        var badDir = good
        badDir.patch32(at: badDir.count - 22 + 16, 0x00FF_FFFF)
        XCTAssertThrowsError(try ZipArchive(data: badDir), "central directory offset past EOF")

        var badLocal = good
        let cd = Int(badLocal.read32(at: badLocal.count - 22 + 16))
        badLocal.patch32(at: cd + 42, 0x00FF_FFFF)
        let zip = try ZipArchive(data: badLocal)
        XCTAssertThrowsError(try zip.read("a.txt"), "local header offset past EOF")

        var badSize = good
        badSize.patch32(at: cd + 20, 0x00FF_FFFF)
        XCTAssertThrowsError(try ZipArchive(data: badSize).read("a.txt"), "compressed size past EOF")
    }

    func testZipUnsupportedMethodThrows() throws {
        var z = TestZip()
        z.add("a.bz2", data: Data("x".utf8), method: 12)
        XCTAssertThrowsError(try ZipArchive(data: z.build()).read("a.bz2"))
    }

    func testZipRejectsImplausibleDeclaredSizes() throws {
        var z = TestZip()
        z.add("a.txt", String(repeating: "abc", count: 100), deflate: true)
        let good = z.build()
        let cd = Int(good.read32(at: good.count - 22 + 16))

        var huge = good
        huge.patch32(at: cd + 24, 300 << 20)
        XCTAssertThrowsError(try ZipArchive(data: huge).read("a.txt"), "over the 256 MB cap")

        var bomb = good
        bomb.patch32(at: cd + 24, 0x00FF_FFFF)
        XCTAssertThrowsError(try ZipArchive(data: bomb).read("a.txt"), "beyond deflate's maximum ratio")

        var storedHuge = TestZip()
        storedHuge.add("b.txt", "beta")
        var stored = storedHuge.build()
        let scd = Int(stored.read32(at: stored.count - 22 + 16))
        stored.patch32(at: scd + 24, 0xFFFF_FFF0)
        XCTAssertThrowsError(try ZipArchive(data: stored).read("b.txt"))
    }

    // MARK: - EPUBPath

    func testResolveRelativePaths() {
        XCTAssertEqual(EPUBPath.resolve("ch1.xhtml", from: "OEBPS/content.opf"), "OEBPS/ch1.xhtml")
        XCTAssertEqual(EPUBPath.resolve("text/ch1.xhtml", from: "OEBPS/content.opf"), "OEBPS/text/ch1.xhtml")
        XCTAssertEqual(EPUBPath.resolve("ch1.xhtml", from: "content.opf"), "ch1.xhtml")
        XCTAssertEqual(EPUBPath.resolve("./a/./b.png", from: "OEBPS/x.xhtml"), "OEBPS/a/b.png")
    }

    func testResolveParentDirectories() {
        XCTAssertEqual(EPUBPath.resolve("../images/a.png", from: "OEBPS/text/ch1.xhtml"), "OEBPS/images/a.png")
        XCTAssertEqual(EPUBPath.resolve("../../a.png", from: "OEBPS/text/ch1.xhtml"), "a.png")
        XCTAssertEqual(EPUBPath.resolve("../../../../a.png", from: "OEBPS/text/ch1.xhtml"), "a.png",
                       "climbing above the root clamps at the root")
        XCTAssertEqual(EPUBPath.resolve("/OEBPS/a.png", from: "OEBPS/text/ch1.xhtml"), "OEBPS/a.png")
    }

    func testResolveDropsFragmentAndQuery() {
        XCTAssertEqual(EPUBPath.resolve("ch2.xhtml#sec1", from: "OEBPS/content.opf"), "OEBPS/ch2.xhtml")
        XCTAssertEqual(EPUBPath.resolve("a.png?v=2", from: "OEBPS/content.opf"), "OEBPS/a.png")
        XCTAssertEqual(EPUBPath.resolve("a.png?v=2#x", from: "OEBPS/content.opf"), "OEBPS/a.png")
    }

    func testResolvePercentEncoding() {
        XCTAssertEqual(EPUBPath.resolve("My%20Chapter.xhtml", from: "OEBPS/content.opf"), "OEBPS/My Chapter.xhtml")
        XCTAssertEqual(EPUBPath.resolve("caf%C3%A9.xhtml#n", from: "OEBPS/content.opf"), "OEBPS/café.xhtml")
        XCTAssertEqual(EPUBPath.resolve("100%.xhtml", from: "OEBPS/content.opf"), "OEBPS/100%.xhtml",
                       "invalid escapes are kept literally")
    }

    func testResolveFragmentOnlyHrefIsTheBaseDocument() {
        XCTAssertEqual(EPUBPath.resolve("#note1", from: "OEBPS/ch1.xhtml"), "OEBPS/ch1.xhtml")
    }

    func testFragment() {
        XCTAssertEqual(EPUBPath.fragment("ch1.xhtml#fn1"), "fn1")
        XCTAssertEqual(EPUBPath.fragment("#a%20b"), "a b")
        XCTAssertNil(EPUBPath.fragment("ch1.xhtml#"))
        XCTAssertNil(EPUBPath.fragment("ch1.xhtml"))
    }

    // MARK: - XHTMLConverter: structure

    func testHeadingsAndParagraphs() {
        let c = convert("""
        <h1>Part <em>One</em></h1>
        <h3>A   small
            heading</h3>
        <p>Hello
           world.</p><p>Second   paragraph.</p>
        """)
        XCTAssertEqual(c.blocks.map(\.kind), [.heading, .heading, .paragraph, .paragraph])
        XCTAssertEqual(c.blocks.map(\.level), [1, 3, 0, 0])
        XCTAssertEqual(texts(c), ["Part One", "A small heading", "Hello world.", "Second paragraph."])
    }

    func testRenderShiftsHeadingsBelowChapterTitle() {
        let c = convert("<h2>The Title</h2><p>Body.</p><h3>Sub</h3><p>More.</p><h4>Deeper</h4>")
        XCTAssertEqual(rendered(c, title: "The Title"),
                       "# The Title\n\nBody.\n\n### Sub\n\nMore.\n\n#### Deeper\n",
                       "headings keep their depth relative to the removed title heading (h2 -> ##)")
    }

    func testHeadContentScriptsAndHiddenAreSkipped() {
        let c = convert("""
        <script>var x = "<p>no</p>";</script><style>p { color: red }</style>
        <nav epub:type="toc"><ol><li><a href="ch1.xhtml">TOC entry</a></li></ol></nav>
        <div hidden="hidden"><p>Hidden</p></div>
        <p>Visible<span hidden="">secret</span> text</p>
        """)
        XCTAssertEqual(texts(c), ["Visible text"])
    }

    func testEmphasisStrongAndCode() {
        let c = convert("<p>a <em>b</em> <strong>c</strong> <i>d</i> <b>e</b> <code>f()</code> <cite>g</cite></p>")
        XCTAssertEqual(texts(c), ["a *b* **c** *d* **e** `f()` *g*"])
    }

    func testEmphasisTrailingSpaceMovesOutside() {
        XCTAssertEqual(texts(convert("<p><em>word </em>next</p>")), ["*word* next"])
        XCTAssertEqual(texts(convert("<p><strong>Bold  </strong> text</p>")), ["**Bold** text"])
    }

    func testEmptyEmphasisIsDropped() {
        XCTAssertEqual(texts(convert("<p>a<em></em>b</p>")), ["ab"])
    }

    func testWhitespaceOnlyEmphasisIsDropped() {
        let c = convert("<p>ab<strong> </strong>c</p>")
        XCTAssertEqual(texts(c), ["ab c"])
    }

    func testEmphasisLeadingSpaceStaysOutsideMarker() {
        XCTAssertEqual(texts(convert("<p>foo<em> bar</em></p>")), ["foo *bar*"])
    }

    func testExternalLinksKeptInternalLinksFlattened() {
        let c = convert("""
        <p>See <a href="https://example.com/x">the <em>site</em></a>, \
        <a href="mailto:a@b.c">mail</a> and <a href="ch2.xhtml#s">chapter two</a>.</p>
        """)
        XCTAssertEqual(texts(c), ["See [the *site*](https://example.com/x), [mail](mailto:a@b.c) and chapter two."])
    }

    func testNestedListsRenderWithIndentation() {
        let c = convert("""
        <ul>
          <li>A
            <ul><li>B</li><li>C</li></ul>
          </li>
          <li>D</li>
        </ul>
        <ol><li>One</li><li>Two</li></ol>
        """)
        XCTAssertEqual(rendered(c), "# T\n\n- A\n  - B\n  - C\n- D\n\n1. One\n2. Two\n")
    }

    func testListItemWrappingParagraphKeepsItsBullet() {
        let c = convert("<ul><li><p>First</p><p>Continued</p></li><li><p>Second</p></li></ul>")
        XCTAssertEqual(texts(c), ["- First", "  Continued", "- Second"])
    }

    func testBlockquotes() {
        let c = convert("""
        <blockquote><p>Quoted <em>words</em>.</p><p>Second.</p>
        <blockquote><p>Inner.</p></blockquote></blockquote><p>After.</p>
        """)
        XCTAssertEqual(texts(c), ["> Quoted *words*.", "> Second.", "> > Inner.", "After."])
    }

    func testPreservesPreformattedCode() {
        let c = convert("<pre><code>let x = 1 &lt; 2\n    indented()\n</code></pre><p>after</p>")
        XCTAssertEqual(texts(c), ["```\nlet x = 1 < 2\n    indented()\n```", "after"])
    }

    func testHorizontalRuleAndLineBreak() {
        let c = convert("<p>Line one<br/>line two</p><hr/><p>After</p>")
        XCTAssertEqual(texts(c), ["Line one line two", "---", "After"])
        XCTAssertEqual(c.blocks[1].kind, .rule)
    }

    // MARK: - XHTMLConverter: images

    func testImagesResolveAgainstDocumentPath() {
        let log = ImageLog()
        let c = convert("""
        <p>Before<img src="../images/fig%201.png" alt="A [b] c"/>After</p>
        <figure><img src="pic.jpg" alt="Images"/><figcaption>The caption</figcaption></figure>
        <img src="data:image/png;base64,AAAA" alt="inline"/>
        """, images: log)
        XCTAssertEqual(log.requested, ["OEBPS/images/fig 1.png", "OEBPS/text/pic.jpg"])
        XCTAssertEqual(texts(c), ["Before", "![A (b) c](images/fig-1.png)", "After",
                                  "![](images/pic.jpg)", "*The caption*"])
        XCTAssertEqual(c.blocks[1].kind, .image)
    }

    func testImageDroppedWhenResolverReturnsNil() {
        let conv = XHTMLConverter(docPath: Self.docPath) { _ in nil }
        conv.convert(XHTML.doc("<p>Text</p><img src=\"missing.png\" alt=\"x\"/>"))
        XCTAssertEqual(texts(conv), ["Text"])
    }

    func testSVGWrappedCoverImage() {
        let log = ImageLog()
        let c = convert("""
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">\
        <image xlink:href="../images/cover.jpg"/></svg><p>x</p>
        """, images: log)
        XCTAssertEqual(log.requested, ["OEBPS/images/cover.jpg"])
        XCTAssertEqual(texts(c), ["![](images/cover.jpg)", "x"])
    }

    // MARK: - XHTMLConverter: footnotes

    func testEPUB3FootnoteSameDocument() {
        let c = convert("""
        <p>Text<a epub:type="noteref" href="#fn1"><sup>1</sup></a>.</p>
        <aside epub:type="footnote" id="fn1"><p>The <em>note</em>.</p></aside>
        """)
        XCTAssertEqual(texts(c), ["Text[^fn1]."])
        XCTAssertEqual(c.refs, ["fn1\u{1}OEBPS/text/ch1.xhtml#fn1"])
        XCTAssertEqual(c.footnoteDefs, ["OEBPS/text/ch1.xhtml#fn1": "The *note*."])
        XCTAssertEqual(rendered(c), "# T\n\nText[^fn1].\n\n[^fn1]: The *note*.\n")
    }

    func testEndnotesListWithBacklinksInSeparateDocument() {
        let notes = convert("""
        <section epub:type="endnotes" role="doc-endnotes"><ol>
          <li id="note-1"><p>First note. <a href="ch1.xhtml#r1" role="doc-backlink">↩</a></p></li>
          <li id="note-2"><p>Second note.</p></li>
        </ol></section>
        """, docPath: "OEBPS/text/notes.xhtml")
        XCTAssertEqual(notes.footnoteDefs, ["OEBPS/text/notes.xhtml#note-1": "First note.",
                                            "OEBPS/text/notes.xhtml#note-2": "Second note."])
        XCTAssertTrue(notes.blocks.isEmpty, "captured notes are removed from the body")

        // Heuristic detection: no epub:type, fragment looks like a note id.
        let ch = convert("<p>Claim<a href=\"notes.xhtml#note-2\">2</a> and <a href=\"#chapter3\">link</a>.</p>")
        XCTAssertEqual(texts(ch), ["Claim[^note-2] and link."])
        XCTAssertEqual(EPUBConverter.render("T", ch.blocks, refs: ch.refs, defs: notes.footnoteDefs),
                       "# T\n\nClaim[^note-2] and link.\n\n[^note-2]: Second note.\n")
    }

    func testFootnoteRefWithoutDefinitionIsStripped() {
        let c = convert("<p>Dangling<a epub:type=\"noteref\" href=\"#fn9\">9</a> ref.</p>")
        XCTAssertEqual(rendered(c), "# T\n\nDangling ref.\n")
    }

    // MARK: - XHTMLConverter: tables and entities

    func testTables() {
        let c = convert("""
        <table><caption>Results</caption>
          <thead><tr><th>Name</th><th>Value</th></tr></thead>
          <tbody><tr><td>a|b</td><td><em>1</em></td></tr><tr><td>only</td></tr></tbody>
        </table><p>After</p>
        """)
        XCTAssertEqual(texts(c), ["Results", "| Name | Value |\n| --- | --- |\n| a\\|b | *1* |\n| only |  |", "After"])
        XCTAssertEqual(c.blocks[1].kind, .table)
    }

    func testEntities() {
        let c = convert("<p>A&nbsp;B &amp; C &lt;D&gt; &#8212; &#x2019; &mdash;&hellip;&eacute; &ldquo;q&rdquo; x&bogus;y</p>")
        XCTAssertEqual(texts(c), ["A B & C <D> — ’ —…é “q” xy"])
    }

    func testEntitiesInRegexFallbackAreDecoded() {
        // Unclosed <meta> forces the regex fallback.
        let c = convertRaw("<html><head><meta charset=\"utf-8\"></head><body><p>Fish &amp; chips &#8212; &lt;ok&gt;</p></body></html>")
        XCTAssertEqual(texts(c), ["Fish & chips — <ok>"])
    }

    // MARK: - XHTMLConverter: malformed real-world HTML5

    func testHTML5UnclosedVoidTagsDoNotCrash() {
        for body in ["<p>a<br>b</p>", "<p>a<img src=\"x.png\">b</p>", "<hr><p>a</p>", "<p>a</p><meta name=x><p>b</p>",
                     "<p>a<p>b", "<<<>>>", "", "<p>&</p>", "<body><p>unterminated"] {
            let c = convertRaw("<html><body>\(body)</body></html>")
            _ = rendered(c)
        }
    }

    func testUnclosedHrBeforeEndOfBodyKeepsContent() {
        // The parse error only surfaces at </body>, after every block was emitted.
        let c = convertRaw("<html><body><p>A</p><hr><p>B</p></body></html>")
        XCTAssertEqual(texts(c), ["A", "---", "B"])
    }

    func testUnclosedBrDoesNotTruncateRestOfDocument() {
        let c = convertRaw("<html><body><p>One</p><p>Two<br>three</p><p>Four</p></body></html>")
        XCTAssertEqual(texts(c).first, "One")
        XCTAssertEqual(texts(c), ["One", "Two three", "Four"])
    }

    func testUnclosedImgDoesNotTruncateRestOfDocument() {
        let c = convertRaw("<html><body><p>Look</p><p><img src=\"a.png\" alt=\"x\">here</p><p>Next</p></body></html>")
        XCTAssertEqual(texts(c), ["Look", "![x](images/a.png)", "here", "Next"])
    }

    func testHTML5DocumentWithMetaCharsetKeepsStructure() {
        let html = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>Doc Title</title></head><body>
        <h1>Heading</h1>
        <p>Para one<br>continues.</p>
        <ul><li>One</li><li>Two</li></ul>
        <img src="a.png" alt="pic">
        </body></html>
        """
        let c = convertRaw(html)
        XCTAssertFalse(c.blocks.isEmpty, "the regex fallback should at least keep the text")
        XCTAssertEqual(c.blocks.map(\.kind), [.heading, .paragraph, .list, .list, .image])
        XCTAssertEqual(texts(c), ["Heading", "Para one continues.", "- One", "- Two", "![pic](images/a.png)"])
    }

    func testHTML5VoidTagsAndBareAmpersandsParseWithoutFallback() {
        let c = convertRaw("""
        <html><body><h2>Tom & Jerry</h2><p>a<br>b&nbsp;c<wbr>d</p><input type="text"><p>e<img src="x.png"></img>f</p>        <table><colgroup><col span="2"></colgroup><tr><td>1</td><td>2</td></tr></table></body></html>
        """)
        XCTAssertEqual(c.blocks.map(\.kind), [.heading, .paragraph, .paragraph, .image, .paragraph, .table])
        XCTAssertEqual(texts(c), ["Tom & Jerry", "a b cd", "e", "![](images/x.png)", "f", "| 1 | 2 |\n| --- | --- |"])
    }

    func testRegexFallbackOnTagSoupKeepsStructureAndDecodesEntities() {
        let c = convertRaw("""
        <html><head><title>Leak</title></head><body>
        <h2>Head &amp; Shoulders</h2>
        <p>Fish &amp; chips &#8212; &lt;ok&gt;&nbsp;x<br>y
        <ul><li>One<li><p>Two</ul>
        <ol><li>First</ol>
        <img src="../images/a.png" alt="pic">
        <p>Last <b>bold
        </body></html>
        """)
        XCTAssertEqual(c.blocks.map(\.kind), [.heading, .paragraph, .list, .list, .list, .image, .paragraph])
        XCTAssertEqual(c.blocks.first?.level, 2)
        XCTAssertEqual(texts(c), ["Head & Shoulders", "Fish & chips — <ok> x y", "- One", "- Two", "1. First",
                                  "![pic](images/a.png)", "Last bold"])
    }

    func testFailedParseDiscardsPartialOutput() {
        let c = convertRaw("<html><body><p>One</p><p>Two</span></p><p>Three</p></body></html>")
        XCTAssertEqual(texts(c), ["One", "Two", "Three"])
    }

    // MARK: - MarkdownSplitter

    func testMarkdownSplitsOnMultipleH1() {
        let r = MarkdownSplitter.split("# One\n\nAlpha.\n\n## Sub\n\nBeta.\n\n# Two\n\nGamma.\n", fallbackTitle: "Fallback")
        XCTAssertEqual(r.title, "Fallback")
        XCTAssertNil(r.author)
        XCTAssertEqual(r.chapters.map(\.title), ["One", "Two"])
        XCTAssertEqual(r.chapters[0].markdown, "# One\n\nAlpha.\n\n## Sub\n\nBeta.\n")
        XCTAssertEqual(r.chapters[1].markdown, "# Two\n\nGamma.\n")
    }

    func testMarkdownSingleH1WithH2ChaptersPromotesHeadings() {
        let md = """
        # My Book

        ## First

        Text one.

        ### Detail

        ```
        ## not a heading
        ```

        ## Second

        Text two.
        """
        let r = MarkdownSplitter.split(md, fallbackTitle: "Fallback")
        XCTAssertEqual(r.title, "My Book")
        XCTAssertEqual(r.chapters.map(\.title), ["First", "Second"])
        XCTAssertEqual(r.chapters[0].markdown, "# First\n\nText one.\n\n## Detail\n\n```\n## not a heading\n```\n")
        XCTAssertEqual(r.chapters[1].markdown, "# Second\n\nText two.\n")
    }

    func testMarkdownFrontMatterBOMAndCRLF() {
        let md = "\u{FEFF}---\r\ntitle: \"Front Title\"\r\nauthor: 'Jane Doe'\r\n---\r\n# A\r\n\r\nx\r\n# B\r\n\r\ny\r\n"
        let r = MarkdownSplitter.split(md, fallbackTitle: "Fallback")
        XCTAssertEqual(r.title, "Front Title")
        XCTAssertEqual(r.author, "Jane Doe")
        XCTAssertEqual(r.chapters.map(\.markdown), ["# A\n\nx\n", "# B\n\ny\n"])
    }

    func testMarkdownPrefaceKeptOnlyWhenSubstantial() {
        let long = Array(repeating: "word", count: 25).joined(separator: " ")
        let r1 = MarkdownSplitter.split("\(long)\n\n# A\n\nx\n\n# B\n\ny", fallbackTitle: "F")
        XCTAssertEqual(r1.chapters.map(\.title), ["Preface", "A", "B"])
        XCTAssertEqual(r1.chapters[0].markdown, "# Preface\n\n\(long)\n")
        let r2 = MarkdownSplitter.split("short intro\n\n# A\n\nx\n\n# B\n\ny", fallbackTitle: "F")
        XCTAssertEqual(r2.chapters.map(\.title), ["A", "B"])
    }

    func testMarkdownWithoutHeadingsIsOneChapter() {
        let r = MarkdownSplitter.split("Just text.\n#hashtag is not a heading\n", fallbackTitle: "Notes")
        XCTAssertEqual(r.title, "Notes")
        XCTAssertEqual(r.chapters.count, 1)
        XCTAssertEqual(r.chapters[0].markdown, "# Notes\n\nJust text.\n#hashtag is not a heading\n")
    }

    func testMarkdownEmptyInput() {
        let r = MarkdownSplitter.split("", fallbackTitle: "Empty")
        XCTAssertEqual(r.title, "Empty")
        XCTAssertEqual(r.chapters.map(\.title), ["Empty"])
        XCTAssertEqual(ImportText.words(r.chapters[0].markdown), 2, "only the synthesized heading")
    }

    func testMarkdownLeadingThematicBreakIsNotFrontMatter() {
        let r = MarkdownSplitter.split("---\n\nOpening words.\n\n---\n\nMore.\n", fallbackTitle: "F")
        XCTAssertTrue(r.chapters[0].markdown.contains("Opening words."))
    }

    func testMarkdownFrontMatterRequiresKeyValueLines() {
        let yaml = MarkdownSplitter.split("---\ntitle: T\ntags:\n  - a\n---\n\nBody.\n", fallbackTitle: "F")
        XCTAssertEqual(yaml.title, "T")
        XCTAssertEqual(yaml.chapters[0].markdown, "# T\n\nBody.\n")
        let prose = MarkdownSplitter.split("---\nNote: this is prose\nand more prose\n---\n", fallbackTitle: "F")
        XCTAssertEqual(prose.title, "F")
        XCTAssertTrue(prose.chapters[0].markdown.contains("and more prose"))
    }

    func testMarkdownVeryLongSingleChapter() {
        let para = "Lorem ipsum dolor sit amet, consectetur adipiscing elit."
        let body = Array(repeating: para, count: 5000).joined(separator: "\n\n")
        let r = MarkdownSplitter.split("# Only\n\n" + body, fallbackTitle: "F")
        XCTAssertEqual(r.chapters.count, 1)
        XCTAssertEqual(r.title, "Only")
        XCTAssertEqual(ImportText.words(r.chapters[0].markdown), 2 + 8 * 5000)
    }

    // MARK: - PlainTextSplitter

    func testPlainTextChaptersWithSubtitles() {
        let text = """
        Title: The Story
        Author: A. Writer

        CHAPTER I

        The Beginning

        It was a dark
        and stormy night.

        Then it rained.

        Chapter 2

        Short line, with comma,

        More text.
        """
        let r = PlainTextSplitter.split(text, fallbackTitle: "F")
        XCTAssertEqual(r.title, "The Story")
        XCTAssertEqual(r.author, "A. Writer")
        XCTAssertEqual(r.chapters.map(\.title), ["CHAPTER I: The Beginning", "Chapter 2"])
        XCTAssertEqual(r.chapters[0].markdown, "# CHAPTER I: The Beginning\n\nIt was a dark and stormy night.\n\nThen it rained.\n")
        XCTAssertEqual(r.chapters[1].markdown, "# Chapter 2\n\nShort line, with comma,\n\nMore text.\n")
    }

    func testPlainTextFrontMatterAndCROnlyLineEndings() {
        let front = Array(repeating: "front", count: 45).joined(separator: " ")
        let text = "\(front)\r\rPart One\r\rAlpha.\r\rPart Two\r\rBeta."
        let r = PlainTextSplitter.split(text, fallbackTitle: "F")
        XCTAssertEqual(r.chapters.map(\.title), ["Front Matter", "Part One", "Part Two"],
                       "a following line ending in '.' is body text, not a subtitle")
        XCTAssertEqual(r.chapters[0].markdown, "# Front Matter\n\n\(front)\n")
        XCTAssertEqual(r.chapters[1].markdown, "# Part One\n\nAlpha.\n")
    }

    func testPlainTextMarkerNeedsBlankLinesAndTwoMarks() {
        let inline = PlainTextSplitter.split("Chapter 1 starts mid-paragraph\nand keeps going.\n\nChapter 2\n\nx", fallbackTitle: "F")
        XCTAssertEqual(inline.chapters.map(\.title), ["F"], "one isolated marker is not enough to split")
        XCTAssertEqual(inline.chapters[0].markdown,
                       "# F\n\nChapter 1 starts mid-paragraph and keeps going.\n\nChapter 2\n\nx\n")
    }

    func testPlainTextEmptyInput() {
        let r = PlainTextSplitter.split("", fallbackTitle: "Empty")
        XCTAssertEqual(r.chapters.map(\.title), ["Empty"])
        XCTAssertEqual(r.chapters[0].markdown, "# Empty\n\n\n")
    }

    func testPlainTextVeryLongSingleChapter() {
        let line = "the quick brown fox jumps over the lazy dog"
        let text = Array(repeating: line, count: 20_000).joined(separator: "\n")
        let r = PlainTextSplitter.split(text, fallbackTitle: "Long")
        XCTAssertEqual(r.chapters.count, 1)
        XCTAssertEqual(ImportText.words(r.chapters[0].markdown), 2 + 9 * 20_000)
        XCTAssertFalse(r.chapters[0].markdown.contains("\n\n\n"))
    }

    func testPlainTextProseLineIsNotAChapterMarker() {
        let text = "Intro.\n\nPart mid-way through, she stopped.\n\nMore.\n\nChapter 1\n\nA.\n\nChapter 2\n\nB."
        let r = PlainTextSplitter.split(text, fallbackTitle: "F")
        XCTAssertEqual(r.chapters.map(\.title), ["Chapter 1", "Chapter 2"])
    }

    func testPlainTextChapterMarkerValidation() {
        XCTAssertTrue(PlainTextSplitter.isChapterMarker("CHAPTER XIV"))
        XCTAssertTrue(PlainTextSplitter.isChapterMarker("Part iv: The Return"))
        XCTAssertTrue(PlainTextSplitter.isChapterMarker("Chapter 3. Into the Woods"))
        XCTAssertTrue(PlainTextSplitter.isChapterMarker("Book One"))
        XCTAssertFalse(PlainTextSplitter.isChapterMarker("Part mid-way through, she stopped."))
        XCTAssertFalse(PlainTextSplitter.isChapterMarker("Book civil war histories"))
        XCTAssertFalse(PlainTextSplitter.isChapterMarker("Chapter IIII"))
        XCTAssertFalse(PlainTextSplitter.isChapterMarker("Section 2 of the act applies here."))
        XCTAssertFalse(PlainTextSplitter.isChapterMarker("Book one was the best,"))
    }

    // MARK: - ImportText / EPUBConverter helpers

    func testSlugAndBookID() {
        XCTAssertEqual(ImportText.slug("Héllo, Wörld! 2nd Ed."), "hello-world-2nd-ed")
        XCTAssertEqual(ImportText.slug("  ---  "), "untitled")
        XCTAssertEqual(ImportText.slug(String(repeating: "ab ", count: 40), max: 10), "ab-ab-ab-a")
        XCTAssertEqual(ImportText.bookID(title: "Tiny", author: "Ann"), ImportText.bookID(title: "TINY", author: "ann"))
        XCTAssertTrue(ImportText.bookID(title: "Tiny", author: "Ann").hasPrefix("imp-tiny-"))
    }

    func testPickTitle() {
        XCTAssertEqual(EPUBConverter.pickTitle(nav: "  The   Start ", heading: nil, fallbackN: 0), "The Start")
        XCTAssertEqual(EPUBConverter.pickTitle(nav: "1", heading: "The Start", fallbackN: 0), "The Start")
        XCTAssertEqual(EPUBConverter.pickTitle(nav: "IV", heading: nil, fallbackN: 0), "Chapter IV")
        XCTAssertEqual(EPUBConverter.pickTitle(nav: nil, heading: "Chapter 3", fallbackN: 0), "Chapter 3")
        XCTAssertEqual(EPUBConverter.pickTitle(nav: nil, heading: nil, fallbackN: 4), "Section 5")
        XCTAssertEqual(EPUBConverter.pickTitle(nav: "THE LONG NIGHT", heading: nil, fallbackN: 0), "The Long Night")
    }

    // MARK: - EPUB end to end

    private static func tinyEPUB(deflateChapters: Bool = true) -> Data {
        var z = TestZip()
        z.add("mimetype", "application/epub+zip")
        z.add("META-INF/container.xml", """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """)
        z.add("OEBPS/content.opf", """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Tiny Book</dc:title>
            <dc:creator>Ann Author</dc:creator>
            <dc:description>&lt;p&gt;A &lt;b&gt;tiny&lt;/b&gt; book.&lt;/p&gt;</dc:description>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="cover" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="text/ch%202.xhtml" media-type="application/xhtml+xml"/>
            <item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
            <item id="fig" href="images/fig.png" media-type="image/png"/>
          </manifest>
          <spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="c2"/><itemref idref="notes"/></spine>
        </package>
        """)
        z.add("OEBPS/nav.xhtml", """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol>
          <li><a href="text/cover.xhtml">Cover</a></li>
          <li><a href="text/ch1.xhtml">The   Beginning</a></li>
          <li><a href="text/ch%202.xhtml#top">THE MIDDLE PART</a></li>
        </ol></nav></body></html>
        """)
        z.add("OEBPS/text/cover.xhtml", String(decoding: XHTML.doc("<img src=\"../images/fig.png\" alt=\"Cover\"/>"), as: UTF8.self))
        z.add("OEBPS/text/ch1.xhtml", String(decoding: XHTML.doc("""
        <h1>The Beginning</h1>
        <p>It was a <em>dark</em> night.<a epub:type="noteref" href="notes.xhtml#n1">1</a></p>
        <img src="../images/fig.png" alt="Figure"/>
        """), as: UTF8.self), deflate: deflateChapters)
        z.add("OEBPS/text/ch 2.xhtml", String(decoding: XHTML.doc("""
        <h2 id="top">The Middle Part</h2><p>More text here &amp; there.</p>
        """), as: UTF8.self), deflate: deflateChapters)
        z.add("OEBPS/text/notes.xhtml", String(decoding: XHTML.doc("""
        <aside epub:type="footnote" id="n1"><p>A note.</p></aside>
        """), as: UTF8.self))
        z.add("OEBPS/images/fig.png", data: Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))
        return z.build()
    }

    func testEPUBConverterEndToEnd() throws {
        for deflate in [false, true] {
            let zip = try ZipArchive(data: Self.tinyEPUB(deflateChapters: deflate))
            let r = try EPUBConverter(zip: zip, fallbackTitle: "fallback").run()
            XCTAssertEqual(r.title, "Tiny Book")
            XCTAssertEqual(r.author, "Ann Author")
            XCTAssertEqual(r.description, "A tiny book.")
            XCTAssertEqual(r.chapters.map(\.title), ["The Beginning", "The Middle Part"])
            XCTAssertEqual(r.chapters[0].markdown,
                           "# The Beginning\n\nIt was a *dark* night.[^n1]\n\n![Figure](images/fig.png)\n\n[^n1]: A note.\n")
            XCTAssertEqual(r.chapters[1].markdown, "# The Middle Part\n\nMore text here & there.\n")
            XCTAssertEqual(r.images, ["images/fig.png": Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])])
        }
    }

    func testEPUBWithoutContainerOrSpineThrows() throws {
        var z = TestZip()
        z.add("mimetype", "application/epub+zip")
        XCTAssertThrowsError(try EPUBConverter(zip: try ZipArchive(data: z.build()), fallbackTitle: "x").run())

        z.add("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"p.opf\"/></rootfiles></container>")
        z.add("p.opf", "<package><metadata/><manifest/><spine/></package>")
        XCTAssertThrowsError(try EPUBConverter(zip: try ZipArchive(data: z.build()), fallbackTitle: "x").run()) {
            guard case ImportError.badEPUB = $0 else { return XCTFail("expected badEPUB, got \($0)") }
        }
    }

    func testFootnoteKeysStayDistinctWhenDocumentsMerge() throws {
        var z = TestZip()
        z.add("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"OEBPS/p.opf\"/></rootfiles></container>")
        z.add("OEBPS/p.opf", """
        <package><metadata/><manifest>
          <item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>
          <item id="b" href="b.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>
        """)
        z.add("OEBPS/a.xhtml", String(decoding: XHTML.doc("""
        <h1>Chapter</h1><p>A<a epub:type="noteref" href="#fn1">1</a>.</p>
        <aside epub:type="footnote" id="fn1"><p>Note A.</p></aside>
        """), as: UTF8.self))
        z.add("OEBPS/b.xhtml", String(decoding: XHTML.doc("""
        <p>B<a epub:type="noteref" href="#fn1">1</a> and again<a epub:type="noteref" href="#fn1">1</a>.</p>
        <aside epub:type="footnote" id="fn1"><p>Note B.</p></aside>
        """), as: UTF8.self))
        let r = try EPUBConverter(zip: try ZipArchive(data: z.build()), fallbackTitle: "x").run()
        XCTAssertEqual(r.chapters.map(\.markdown), [
            "# Chapter\n\nA[^fn1].\n\nB[^fn1-2] and again[^fn1-2].\n\n[^fn1]: Note A.\n\n[^fn1-2]: Note B.\n"
        ])
    }

    // MARK: - BookConverter (writes to ImportedStore; cleaned up)

    private var createdBookIDs: [String] = []
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocumentImportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for id in createdBookIDs { try? FileManager.default.removeItem(at: ImportedStore.bookDir(id)) }
        createdBookIDs = []
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func writeTemp(_ name: String, _ data: Data) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func convertFile(_ url: URL) throws -> String {
        let id = try BookConverter.convert(fileAt: url)
        createdBookIDs.append(id)
        return id
    }

    private func manifest(_ id: String) throws -> [String: Any] {
        let data = try Data(contentsOf: ImportedStore.bookDir(id).appendingPathComponent("book.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testBookConverterEPUBEndToEnd() throws {
        let url = try writeTemp("Tiny_Book-test.epub", Self.tinyEPUB())
        let id = try convertFile(url)
        XCTAssertEqual(id, ImportText.bookID(title: "Tiny Book", author: "Ann Author"))

        let m = try manifest(id)
        XCTAssertEqual(m["name"] as? String, "Tiny Book")
        XCTAssertEqual(m["author"] as? String, "Ann Author")
        let chapters = try XCTUnwrap(m["chapters"] as? [[String: Any]])
        XCTAssertEqual(chapters.compactMap { $0["title"] as? String }, ["The Beginning", "The Middle Part"])
        XCTAssertEqual(chapters.compactMap { $0["prefix"] as? String }, ["ch00-the-beginning", "ch01-the-middle-part"])

        let dir = ImportedStore.bookDir(id)
        let ch1 = try String(contentsOf: dir.appendingPathComponent("chapters/ch00-the-beginning.v0.md"), encoding: .utf8)
        XCTAssertTrue(ch1.hasPrefix("# The Beginning\n"))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("images/fig.png")),
                       Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))

        // Re-importing the same book replaces it in place.
        XCTAssertEqual(try convertFile(url), id)
        XCTAssertTrue(ImportedStore.exists(id))
    }

    func testBookConverterMarkdownAndText() throws {
        let md = try convertFile(try writeTemp("notes-test.md", Data("# A\n\nalpha\n\n# B\n\nbeta\n".utf8)))
        XCTAssertEqual((try manifest(md)["chapters"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(try manifest(md)["name"] as? String, "notes test")

        let txt = try convertFile(try writeTemp("plain_test.txt", Data("Hello there.".utf8)))
        XCTAssertEqual(try manifest(txt)["author"] as? String, "Imported")
    }

    func testBookConverterRejectsUnsupportedAndBrokenFiles() throws {
        XCTAssertThrowsError(try convertFile(try writeTemp("x.pdf", Data("%PDF".utf8)))) {
            guard case ImportError.unsupported = $0 else { return XCTFail("got \($0)") }
        }
        XCTAssertThrowsError(try convertFile(try writeTemp("broken.epub", Data(repeating: 0, count: 100)))) {
            guard case ImportError.badArchive = $0 else { return XCTFail("got \($0)") }
        }
        XCTAssertFalse(BookConverter.supports(URL(fileURLWithPath: "/a/b.pdf")))
        XCTAssertTrue(BookConverter.supports(URL(fileURLWithPath: "/a/b.EPUB")))
    }

    func testBookConverterEmptyMarkdownThrowsEmpty() throws {
        let url = try writeTemp("empty-test.md", Data())
        XCTAssertThrowsError(try convertFile(url)) {
            guard case ImportError.empty = $0 else { return XCTFail("got \($0)") }
        }
    }

    func testBookConverterDropsHeadingOnlyChapters() throws {
        let id = try convertFile(try writeTemp("parts-test.md", Data("# Part One\n\n# Chapter 1\n\nText.\n".utf8)))
        let titles = (try manifest(id)["chapters"] as? [[String: Any]])?.compactMap { $0["title"] as? String }
        XCTAssertEqual(titles, ["Chapter 1"])
    }
}
