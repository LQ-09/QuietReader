import AppKit
import PDFKit

@main struct AppendixCheck {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let source = root.appendingPathComponent("source.pdf")
                let image = NSImage(size: NSSize(width: 500, height: 700), flipped: false) { rect in NSColor.white.setFill(); rect.fill(); return true }
                let document = PDFDocument(); document.insert(PDFPage(image: image)!, at: 0)
                precondition(document.write(to: source))
                let before = try Data(contentsOf: source)
                let reader = Reader(); reader.open(source)
                let answer = (1...60).map { "## Calculation \($0)\nGiven the values, \\(a^2+b^2=c^2\\)." }.joined(separator: "\n\n")
                    + "\nEND OF TEMPORARY ANSWER"
                try await reader.appendAnswer(answer)
                precondition(!reader.rendering && reader.pageCount > 2)
                precondition(reader.page == 1, "A new answer must preserve the current PDF page")
                let shown = reader.pdf.document!
                precondition(shown.string?.contains("END OF TEMPORARY ANSWER") == true)
                let originalSize = shown.page(at: 0)!.bounds(for: .cropBox).size
                for index in 1..<shown.pageCount {
                    let size = shown.page(at: index)!.bounds(for: .cropBox).size
                    precondition(abs(size.width - originalSize.width) < 1 && abs(size.height - originalSize.height) < 1,
                                 "Temporary page size \(size) does not match \(originalSize)")
                }
                let after = try Data(contentsOf: source)
                precondition(after == before, "Source PDF changed")
                reader.discardSession()
                precondition(reader.pdf.document == nil && reader.pageCount == 0)
                reader.open(source)
                precondition(reader.pageCount == 1 && !reader.rendering)
                print("PASS: answers paginate at the source size and leave no pages after reopening")
                print("PASS: source bytes unchanged")
                try FileManager.default.removeItem(at: root)
                exit(0)
            } catch { print("FAIL: \(error)"); exit(1) }
        }
        app.run()
    }
}
