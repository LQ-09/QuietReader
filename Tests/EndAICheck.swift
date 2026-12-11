import AppKit
import PDFKit

// Local check of the ⌘J bookmark toggle. No network, no keychain, no API request.
@main struct EndAICheck {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                func makePDF(_ name: String, pages: Int) -> URL {
                    let target = root.appendingPathComponent(name); let document = PDFDocument()
                    for index in 0..<pages {
                        let image = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { rect in NSColor.white.setFill(); rect.fill(); return true }
                        document.insert(PDFPage(image: image)!, at: index)
                    }
                    precondition(document.write(to: target)); return target
                }
                let first = makePDF("a.pdf", pages: 8), second = makePDF("b.pdf", pages: 3)
                let before = try Data(contentsOf: first)
                let reader = Reader()
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = reader.pdf; reader.pdf.frame = NSRect(x: 0, y: 0, width: 700, height: 600); window.orderFrontRegardless()
                reader.open(first)
                try await Task.sleep(for: .milliseconds(200))
                let page4 = reader.pdf.document!.page(at: 3)!
                reader.pdf.go(to: PDFDestination(page: page4, at: NSPoint(x: 0, y: 500)))
                try await Task.sleep(for: .milliseconds(200))
                let startPage = reader.page, startPoint = reader.pdf.currentDestination!.point
                precondition(startPage >= 4, "setup: expected to be on page 4+, got \(startPage)")
                for round in 1...3 {
                    reader.toggleEnd(); try await Task.sleep(for: .milliseconds(400))
                    precondition(reader.atEnd && reader.page == 8, "round \(round): should be on last page, got \(reader.page)")
                    reader.toggleEnd(); try await Task.sleep(for: .milliseconds(400))
                    let back = reader.pdf.currentDestination!
                    precondition(!reader.atEnd && reader.page == startPage, "round \(round): should return to page \(startPage), got \(reader.page)")
                    precondition(abs(back.point.y - startPoint.y) < 3, "round \(round): in-page position drifted \(startPoint.y) -> \(back.point.y)")
                }
                print("PASS: ⌘J jumps to end and back to the same page and in-page position, 3 rounds")
                reader.toggleEnd(); try await Task.sleep(for: .milliseconds(300))
                precondition(reader.atEnd)
                reader.open(second)
                precondition(!reader.atEnd && reader.pageCount == 3)
                try await Task.sleep(for: .milliseconds(300))
                reader.toggleEnd(); try await Task.sleep(for: .milliseconds(300))
                reader.toggleEnd(); try await Task.sleep(for: .milliseconds(300))
                precondition(reader.page == 1, "stale bookmark from the old PDF was used; page \(reader.page)")
                print("PASS: opening another PDF clears the old bookmark and leaves the end view")
                // 144-page continuous document; the AI section resizes the PDF view like the real layout does.
                let big = makePDF("c.pdf", pages: 144)
                reader.open(big); try await Task.sleep(for: .milliseconds(300))
                for (target, offset) in [(2, 0.0), (2, 400.0), (37, 250.0), (100, 0.0), (143, 300.0)] {
                    reader.pdf.frame.size.height = 600
                    reader.pageInput = String(target); reader.go()
                    if offset > 0, let p = reader.pdf.document?.page(at: target - 1) {
                        reader.pdf.go(to: PDFDestination(page: p, at: NSPoint(x: 0, y: 792 - offset)))
                    }
                    try await Task.sleep(for: .milliseconds(300))
                    let shown = reader.page
                    precondition(shown == target, "setup: page bar shows \(shown), expected \(target)")
                    reader.toggleEnd(); reader.pdf.frame.size.height = 300      // AI section appears
                    try await Task.sleep(for: .milliseconds(700))
                    precondition(reader.atEnd && reader.page == 144, "144-page: should be at the last page, got \(reader.page)")
                    reader.toggleEnd(); reader.pdf.frame.size.height = 600      // AI section disappears
                    try await Task.sleep(for: .milliseconds(1200))
                    precondition(!reader.atEnd && reader.page == target, "144-page: page bar \(target) -> \(reader.page) after return")
                    precondition(reader.pdf.currentPage === reader.pdf.document!.page(at: target - 1), "currentPage differs from page bar")
                }
                print("PASS: 144-page document returns to the page shown in the page bar (pages 2, 37, 100, 143 incl. mid-page)")
                let after = try Data(contentsOf: first)
                precondition(after == before, "source PDF changed")
                print("PASS: source PDF bytes unchanged")
                exit(0)
            } catch { print("FAIL: \(error)"); exit(1) }
        }
        app.run()
    }
}
