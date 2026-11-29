import XCTest
@testable import LineupiOS

final class SiloEbookTests: XCTestCase {

    // MARK: - Progress Token & Reader Settings

    func testEbookProgressLocationEncodingAndDecoding() {
        let epubLoc = SiloEbookProgress.chapterLocation(spineIndex: 4, fraction: 0.375)
        XCTAssertEqual(epubLoc, "ch:4:0.3750")

        let epubProgress = SiloEbookProgress(
            contentID: "book-1",
            fileID: "file-1",
            location: epubLoc,
            progress: 0.42,
            updatedAt: Date()
        )
        let parsed = epubProgress.parsedChapterLocation
        XCTAssertEqual(parsed?.spineIndex, 4)
        XCTAssertEqual(parsed?.fraction ?? -1, 0.375, accuracy: 0.001)
        XCTAssertNil(epubProgress.parsedPDFPageIndex)

        let pdfLoc = SiloEbookProgress.pdfLocation(pageIndex: 17)
        XCTAssertEqual(pdfLoc, "pdf:17")
        let pdfProgress = SiloEbookProgress(
            contentID: "book-2",
            fileID: "file-2",
            location: pdfLoc,
            progress: 0.5,
            updatedAt: Date()
        )
        XCTAssertEqual(pdfProgress.parsedPDFPageIndex, 17)
        XCTAssertNil(pdfProgress.parsedChapterLocation)
    }

    func testReaderSettingsRoundTrip() {
        let suite = "SiloEbookTests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var settings = SiloEbookReaderSettings()
        settings.theme = .sepia
        settings.font = .palatino
        settings.fontSize = 23
        settings.lineSpacing = 1.8
        settings.margins = .wide
        settings.justified = false
        settings.readingMode = .scroll
        settings.keepScreenAwake = false
        settings.save(defaults: defaults)

        let restored = SiloEbookReaderSettings.load(defaults: defaults)
        XCTAssertEqual(restored, settings)
    }

    func testLocalProgressStoreMergeContinueReading() {
        let suite = "SiloEbookTests.progress.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SiloLocalEbookProgressStore(defaults: defaults)
        let profileID = UUID()

        // Book 1 opened at 0% (page 1) and Book 2 at 35%: BOTH must remain tracked!
        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        store.save(
            profileID: profileID,
            contentID: "ebook-1",
            fileID: "file-1",
            title: "Dune",
            posterURL: nil,
            location: "ch:0:0.0000",
            progress: 0.0,
            now: t1
        )
        store.save(
            profileID: profileID,
            contentID: "ebook-2",
            fileID: "file-2",
            title: "Hyperion",
            posterURL: nil,
            location: "ch:2:0.5000",
            progress: 0.35,
            now: t2
        )

        // When merged on Silo Home with Continue Watching + Continue Listening,
        // Continue Reading must appear directly below Continue Listening with BOTH books.
        let homeRows = [
            ServerLibraryRow(id: "cw", title: "Continue Watching", items: []),
            ServerLibraryRow(id: "cl", title: "Continue Listening", items: []),
            ServerLibraryRow(id: "recent", title: "Recently Added", items: [])
        ]
        let rows = store.mergeContinueReading(into: homeRows, profileID: profileID, placeBelowContinueListening: true)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[2].title, "Continue Reading")
        XCTAssertEqual(rows[2].items.map(\.id), ["ebook-2", "ebook-1"])
        XCTAssertEqual(rows[2].items.first?.isEbook, true)
    }

    func testMediaItemEbookFlags() {
        let book = MediaItem(
            id: "eb-42",
            name: "Project Hail Mary",
            type: "Ebook",
            overview: nil,
            productionYear: 2021,
            primaryImageAspectRatio: 2 / 3,
            childCount: nil
        )
        XCTAssertTrue(book.isEbook)
        XCTAssertTrue(book.hasDetailPage)
        XCTAssertTrue(book.opensPage)

        let lib = MediaItem(
            id: "silo-ebook-library:lib-7",
            name: "Books",
            type: "CollectionFolder",
            overview: nil,
            productionYear: nil,
            primaryImageAspectRatio: 2 / 3,
            childCount: nil
        )
        XCTAssertTrue(lib.isEbookLibrary)
        XCTAssertEqual(SiloClient.libraryID(lib), "lib-7")
    }

    // MARK: - Pure-Swift EPUB ZIP Extraction, Spine, TOC & Search

    func testEPUBParserExtractsSpineTOCAndFullTextSearch() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LineupEPUBTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let epubURL = tempRoot.appendingPathComponent("sample.epub")
        let extractDir = tempRoot.appendingPathComponent("out", isDirectory: true)

        let entries: [(String, String)] = [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles>
                    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
                  </rootfiles>
                </container>
                """),
            ("OEBPS/content.opf", """
                <?xml version="1.0" encoding="UTF-8"?>
                <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
                  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                    <dc:title>Signal &amp; Stars</dc:title>
                    <dc:creator>Ada Vance</dc:creator>
                  </metadata>
                  <manifest>
                    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
                    <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
                  </manifest>
                  <spine toc="ncx">
                    <itemref idref="c1"/>
                    <itemref idref="c2"/>
                  </spine>
                </package>
                """),
            ("OEBPS/toc.ncx", """
                <?xml version="1.0" encoding="UTF-8"?>
                <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
                  <navMap>
                    <navPoint id="p1" playOrder="1">
                      <navLabel><text>Chapter One: Departure</text></navLabel>
                      <content src="ch1.xhtml"/>
                    </navPoint>
                    <navPoint id="p2" playOrder="2">
                      <navLabel><text>Chapter Two: Orbit</text></navLabel>
                      <content src="ch2.xhtml"/>
                    </navPoint>
                  </navMap>
                </ncx>
                """),
            ("OEBPS/ch1.xhtml", """
                <html xmlns="http://www.w3.org/1999/xhtml">
                <head><title>Chapter One</title></head>
                <body><h1>Departure</h1><p>The obsidian shuttle cleared the launch tower at midnight.</p></body>
                </html>
                """),
            ("OEBPS/ch2.xhtml", """
                <html xmlns="http://www.w3.org/1999/xhtml">
                <head><title>Chapter Two</title></head>
                <body><h1>Orbit</h1><p>Far above the clouds, the navigator calibrated the obsidian compass twice.</p></body>
                </html>
                """)
        ]

        try Self.buildStoredZip(entries: entries).write(to: epubURL)

        let book = try MobileEPUBParser.parse(epubURL: epubURL, extractTo: extractDir)
        XCTAssertEqual(book.title, "Signal & Stars")
        XCTAssertEqual(book.author, "Ada Vance")
        XCTAssertEqual(book.spine.count, 2)
        XCTAssertEqual(book.spine[0].title, "Chapter One: Departure")
        XCTAssertEqual(book.spine[1].title, "Chapter Two: Orbit")
        XCTAssertEqual(book.toc.count, 2)
        XCTAssertGreaterThan(book.totalWords, 15)

        let hits = book.search("obsidian")
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[0].spineIndex, 0)
        XCTAssertEqual(hits[1].spineIndex, 1)

        let overall = book.overallProgress(spineIndex: 1, chapterFraction: 0.5)
        XCTAssertGreaterThan(overall, 0.5)
        XCTAssertLessThan(overall, 1.0)

        let pagesLeft = book.estimatedPagesLeftInBook(spineIndex: 0, pageInChapter: 2, pagesInChapter: 5)
        XCTAssertGreaterThanOrEqual(pagesLeft, 3)
    }

    // Minimal valid ZIP writer using STORED (method 0) entries for unit testing.
    private static func buildStoredZip(entries: [(String, String)]) -> Data {
        var archive = Data()
        var centralDir = Data()

        func appendUInt16(_ d: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendUInt32(_ d: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }

        for (name, body) in entries {
            let nameData = Data(name.utf8)
            let bodyData = Data(body.utf8)
            let offset = UInt32(archive.count)

            // Local file header
            appendUInt32(&archive, 0x04034b50)
            appendUInt16(&archive, 20)
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0) // STORED
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0)
            appendUInt32(&archive, 0) // CRC (not checked by parser)
            appendUInt32(&archive, UInt32(bodyData.count))
            appendUInt32(&archive, UInt32(bodyData.count))
            appendUInt16(&archive, UInt16(nameData.count))
            appendUInt16(&archive, 0)
            archive.append(nameData)
            archive.append(bodyData)

            // Central directory header
            appendUInt32(&centralDir, 0x02014b50)
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, 0)
            appendUInt32(&centralDir, UInt32(bodyData.count))
            appendUInt32(&centralDir, UInt32(bodyData.count))
            appendUInt16(&centralDir, UInt16(nameData.count))
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, 0)
            appendUInt32(&centralDir, offset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        // End of central directory
        appendUInt32(&archive, 0x06054b50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, UInt16(entries.count))
        appendUInt16(&archive, UInt16(entries.count))
        appendUInt32(&archive, cdSize)
        appendUInt32(&archive, cdOffset)
        appendUInt16(&archive, 0)

        return archive
    }
}
