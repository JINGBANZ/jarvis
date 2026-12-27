import Foundation
import JarvisCore
import JarvisSession
import Testing
import ZIPFoundation

/// Uses the real helper process, which the build puts next to the test runner.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReferenceRuntimeTests {
    @Test func everyFormatIsSearchableAndADamagedFileSaysSo() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/bin/pdftotext"), "Install poppler-utils.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let phrases = [
            "plan.txt": "The canary runs for nine days", "storage.md": "Shards are split by tenant",
            "minutes.docx": "The review board meets on Thursday", "handbook.pdf": "Refunds settle within four hours",
        ]
        try Data(phrases["plan.txt"]!.utf8).write(to: folder.appendingPathComponent("plan.txt"))
        try Data("# Storage\n\n\(phrases["storage.md"]!)".utf8).write(to: folder.appendingPathComponent("storage.md"))
        try writeDOCX(phrases["minutes.docx"]!, to: folder.appendingPathComponent("minutes.docx"))
        try pdf(phrases["handbook.pdf"]!).write(to: folder.appendingPathComponent("handbook.pdf"))
        try Data("%PDF-1.4\n".utf8).write(to: folder.appendingPathComponent("damaged.pdf"))

        let runtime = ReferenceRuntime(home: root.appendingPathComponent("store"))
        runtime.configure(enabled: true, sources: [ReferenceSourceSelection(path: folder.path, isDirectory: true)])
        let start = UUID()
        _ = try await runtime.library.admit(startID: start, deadline: .now + .seconds(30))
        let admitted = try runtime.library.accept(startID: start)

        for (name, phrase) in phrases {
            var result = try await admitted.session.search(query: phrase, documentIDs: nil)
            while result.coverage.searchedDocuments < phrases.count {
                try await Task.sleep(for: .milliseconds(50))
                result = try await admitted.session.search(query: phrase, documentIDs: nil)
            }
            #expect(result.hits.first?.name == name)
            #expect(result.hits.first?.text.contains(phrase) == true)
        }
        let damaged = try #require(admitted.context.documentCatalog?.entries.first { $0.name == "damaged.pdf" })
        await #expect(throws: ReferenceAccessFailure(reason: .unsupportedFormat)) {
            try await admitted.session.read(documentID: damaged.documentID, offset: 0, revisionID: nil)
        }
        await runtime.stop()
    }

    private func writeDOCX(_ text: String, to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, content) in [
            ("_rels/.rels", """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" \
                Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" \
                Target="word/document.xml"/></Relationships>
                """),
            ("word/document.xml", """
                <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r>\
                <w:t>\(text)</w:t></w:r></w:p></w:body></w:document>
                """),
        ] {
            let data = Data(content.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { offset, count in
                data.dropFirst(Int(offset)).prefix(count)
            }
        }
    }

    private func pdf(_ text: String) -> Data {
        let content = "BT /F1 14 Tf 50 700 Td (\(text)) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ]
        var file = "%PDF-1.4\n"
        var offsets = "0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            offsets += String(format: "%010d 00000 n \n", file.utf8.count)
            file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let table = file.utf8.count
        file += "xref\n0 6\n\(offsets)trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n"
        return Data(file.utf8)
    }
}
