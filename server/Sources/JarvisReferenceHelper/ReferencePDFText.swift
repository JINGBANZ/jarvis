#if !canImport(PDFKit)
import Foundation

/// Reads PDFs with poppler's `pdftotext`, which the pool runs and limits in place of its own worker.
enum ReferencePDFText {
    /// `prlimit` becomes `pdftotext`, so the pool still watches the right process. The processor time only
    /// matters once the helper is gone: the pool ends a conversion sooner.
    static func configure(_ process: Process, input: URL, output: URL) {
        let seconds = ReferenceConversionPool.wallTime.components.seconds + 5
        process.executableURL = URL(fileURLWithPath: "/usr/bin/prlimit")
        process.arguments = ["--fsize=\(ReferenceTextOutput.maximumBytes)", "--cpu=\(seconds)",
                             "pdftotext", input.path, output.path]
    }

    static func failure(_ process: Process) -> ReferenceConversionError {
        switch (process.terminationReason, process.terminationStatus) {
        case (.exit, 126...127): .converterMissing
        case (.exit, 1), (.exit, 3): .unsupportedFormat // Damaged or locked, as PDFKit reports them.
        case (.uncaughtSignal, SIGXFSZ): .limitExceeded
        default: .invalidDocument
        }
    }

    /// Every page ends with a form feed. `pdftotext` ignores a full disk, so text without one was cut off.
    static func pages(in text: String) throws -> String {
        let pageEnd = UInt8(ascii: "\u{0C}")
        guard text.utf8.last == pageEnd else { throw ReferenceConversionError.diskFull }
        guard text.utf8.contains(where: { $0 != pageEnd }) else { throw ReferenceConversionError.unsupportedFormat }
        return String(decoding: text.utf8.map { $0 == pageEnd ? UInt8(ascii: "\n") : $0 }, as: UTF8.self)
    }
}
#endif
