import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers

@MainActor final class Reader: ObservableObject {
    let pdf = PDFView()
    private(set) var sourcePageCount = 0
    @Published var rendering = false
    private var documentSession = UUID()
    @Published var url: URL?
    @Published var page = 0
    @Published var pageCount = 0
    @Published var pageInput = "1"
    /// True while the reader is parked at the end of the document with the embedded AI section visible.
    @Published var atEnd = false
    private var bookmark: (page: PDFPage, point: NSPoint)?
    private var jumpToken = 0
    @Published var showThumbnails = false
    @Published var search = ""
    @Published var searchStatus = ""
    @Published var draft = ""
    @Published var error = ""
    @Published var status = ""
    @Published var sending = false
    private var requests: [UUID: Task<Void, Never>] = [:]
    private var layouts: [UUID: Task<PDFDocument, Error>] = [:]
    var hasPendingWork: Bool { !requests.isEmpty || !layouts.isEmpty }
    /// Optional explicit Codex CLI path (tests, custom installs); otherwise located automatically.
    var codexPath: String? = UserDefaults.standard.string(forKey: "codexPath")
    private var matches: [PDFSelection] = []
    private var matchIndex = -1
    private var observers: [NSObjectProtocol] = []
    init() {
        pdf.autoScales = true; pdf.displayMode = .singlePageContinuous; pdf.displayDirection = .vertical
        pdf.backgroundColor = NSColor(calibratedWhite: 0.91, alpha: 1)
        pdf.displaysPageBreaks = true
        observers.append(NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: pdf, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updatePage() }
        })
    }
    func open(_ target: URL) {
        guard let document = PDFDocument(url: target), !document.isLocked, document.pageCount > 0 else {
            error = "无法打开 PDF；文件可能损坏或需要密码。"; return
        }
        discardSession()
        url = target; pdf.document = document; pdf.autoScales = true
        sourcePageCount = document.pageCount; pageCount = document.pageCount; updatePage()
        UserDefaults.standard.set(target.path, forKey: "lastPDF")
    }
    func choosePDF() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf]; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func updatePage() {
        if let document = pdf.document, let current = pdf.currentPage { page = document.index(for: current) + 1; pageInput = String(page) }
    }
    func go() {
        guard let number = Int(pageInput), number > 0, number <= pageCount, let target = pdf.document?.page(at: number - 1) else { pageInput = String(page); return }
        pdf.go(to: target)
    }
    /// ⌘J: first press bookmarks the reading position and jumps to the document end; second press returns.
    func toggleEnd() {
        guard let document = pdf.document, url != nil else { return }
        jumpToken += 1; let token = jumpToken
        if !atEnd {
            bookmark = captureBookmark(document)
            atEnd = true
            Task { [weak self] in
                // Let SwiftUI resize the PDF view for the AI section before scrolling to the end.
                for attempt in 0..<4 {
                    try? await Task.sleep(nanoseconds: attempt == 0 ? 80_000_000 : 120_000_000)
                    guard let self, token == self.jumpToken, self.atEnd, let last = document.page(at: document.pageCount - 1) else { return }
                    let box = last.bounds(for: .cropBox)
                    self.pdf.go(to: NSRect(x: box.minX, y: box.minY, width: box.width, height: 1), on: last)
                    self.updatePage()
                    if self.pdf.currentPage === last { break }
                }
            }
        } else {
            atEnd = false
            let saved = bookmark
            Task { [weak self] in
                // PDFView re-lays out (and may re-fit its scale) after the AI section disappears, which shifts
                // the scroll offset. Re-apply the bookmark until the page indicator agrees with it.
                for attempt in 0..<8 {
                    try? await Task.sleep(nanoseconds: attempt == 0 ? 80_000_000 : 120_000_000)
                    guard let self, token == self.jumpToken, !self.atEnd else { return }
                    if let saved {
                        self.pdf.go(to: PDFDestination(page: saved.page, at: saved.point))
                        self.updatePage()
                        if self.pdf.currentPage === saved.page { break }
                    }
                }
                guard let self, token == self.jumpToken, !self.atEnd else { return }
                self.pdf.window?.makeFirstResponder(self.pdf)
                self.updatePage()
            }
        }
    }
    /// The bookmark follows the page the page indicator shows (`currentPage`). `currentDestination` can name a
    /// neighbouring page in continuous mode, so the in-page position is recomputed for `currentPage` from the
    /// top-left corner of the visible area and clamped to that page.
    private func captureBookmark(_ document: PDFDocument) -> (page: PDFPage, point: NSPoint)? {
        guard let p = pdf.currentPage ?? document.page(at: 0) else { return nil }
        let box = p.bounds(for: .cropBox)
        let corner = NSPoint(x: pdf.bounds.minX, y: pdf.isFlipped ? pdf.bounds.minY : pdf.bounds.maxY)
        let local = pdf.convert(corner, to: p)
        let y = min(max(local.y, box.minY), box.maxY)
        return (p, NSPoint(x: min(max(local.x, box.minX), box.maxX), y: y))
    }
    func find(next: Bool = false) {
        guard !search.isEmpty else { pdf.highlightedSelections = []; matches = []; searchStatus = ""; return }
        if !next {
            matches = pdf.document?.findString(search, withOptions: [.caseInsensitive]) ?? []
            matchIndex = -1
            for match in matches { match.color = NSColor.systemYellow.withAlphaComponent(0.35) }
            pdf.highlightedSelections = matches
        }
        guard !matches.isEmpty else { searchStatus = "无结果"; return }
        matchIndex = (matchIndex + 1) % matches.count
        pdf.setCurrentSelection(matches[matchIndex], animate: true); pdf.go(to: matches[matchIndex])
        searchStatus = "\(matchIndex + 1)/\(matches.count)"
    }
    /// One Codex CLI call per submission; stdin is exactly what the user typed.
    func send() {
        let typed = draft
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        submit(prompt: typed, capturePhoto: false)
    }

    /// Launch with `--desk-paste-test`: F7 only previews the desk photo as a temporary last page in memory.
    /// No Codex call, nothing written or uploaded.
    var deskPasteTest = false
    let deskCameraEnabled = Bundle.main.object(forInfoDictionaryKey: "DeskCameraEnabled") as? Bool == true

    private func pasteDeskTest() {
        guard !sending, !rendering, pdf.document != nil else { return }
        sending = true; error = ""; status = "正在拍摄桌面…"
        let session = documentSession
        requests[session] = Task {
            defer {
                requests.removeValue(forKey: session)
                if session == documentSession { sending = false }
            }
            do {
                let jpeg = try await DeskCamera.capture()
                try Task.checkCancellation()
                guard session == documentSession, let document = pdf.document else { return }
                guard let image = NSImage(data: jpeg), let page = PDFPage(image: image) else {
                    throw ReaderError("无法显示桌面照片。")
                }
                let photo = PDFDocument()
                photo.insert(page, at: 0)
                try appendPages(photo, to: document, jumpToNewPage: true)
                let size = image.representations.first.map { "\($0.pixelsWide)×\($0.pixelsHigh)" } ?? "?"
                status = "桌面预览 · \(size) · 第 \(pageCount) 页"
            } catch { if session == documentSession { self.error = error.localizedDescription; status = "" } }
        }
    }

    func photographDesk() {
        guard deskCameraEnabled else { return }
        if deskPasteTest { pasteDeskTest(); return }
        submit(prompt: "根据图片中的题目作答。计算题请写出公式、数字代入和结果；若题目不清晰，请注明。", capturePhoto: true)
    }

    private func submit(prompt: String, capturePhoto: Bool) {
        guard !sending, !rendering else { return }
        guard url != nil else { error = "请先打开一份 PDF。"; return }
        guard let executable = CodexLocator.find(custom: codexPath) else {
            error = "找不到 Codex CLI。"; return
        }

        if !capturePhoto { draft = "" }
        error = ""; sending = true; status = capturePhoto ? "正在拍摄桌面…" : "搜索中…"
        let session = documentSession
        requests[session] = Task {
            defer {
                requests.removeValue(forKey: session)
                if session == documentSession { sending = false }
            }
            do {
                let photo = capturePhoto ? try await DeskCamera.capture() : nil
                try Task.checkCancellation()
                guard session == documentSession else { return }
                if capturePhoto && !atEnd { toggleEnd() }
                status = "搜索中…"
                let answer = try await CodexRunner.run(prompt: prompt, executable: executable, photo: photo)
                try Task.checkCancellation()
                guard session == documentSession else { return }
                try await appendAnswer(answer)
            } catch {
                guard session == documentSession else { return }
                if !capturePhoto && draft.isEmpty { draft = prompt }
                if error is CancellationError || Task.isCancelled { status = "已停止" }
                else { self.error = error.localizedDescription; status = "" }
            }
        }
    }

    func stop() { requests[documentSession]?.cancel() }

    func discardSession() {
        stop()
        for layout in layouts.values { layout.cancel() }
        documentSession = UUID(); jumpToken += 1
        sending = false; rendering = false; atEnd = false; bookmark = nil
        pdf.document = nil; url = nil; sourcePageCount = 0; pageCount = 0; page = 0; pageInput = "1"
        error = ""; status = ""; draft = ""; search = ""; searchStatus = ""; matches = []
    }

    func finishPendingWork() async {
        let pendingRequests = Array(requests.values)
        let pendingLayouts = Array(layouts.values)
        for request in pendingRequests { request.cancel() }
        for layout in pendingLayouts { layout.cancel() }
        for request in pendingRequests { await request.value }
        for layout in pendingLayouts { _ = await layout.result }
    }

    /// Appends printable answer pages to the displayed copy without writing to the source URL.
    func appendAnswer(_ text: String, resources: URL? = Bundle.main.resourceURL) async throws {
        guard !rendering, let current = pdf.document, let resources,
              let reference = current.page(at: sourcePageCount - 1) else { return }
        let session = documentSession
        let bounds = reference.bounds(for: .cropBox)
        let paperSize = reference.rotation % 180 == 0
            ? bounds.size : NSSize(width: bounds.height, height: bounds.width)
        rendering = true; status = "排版中…"
        let layoutID = UUID()
        let answer = ChatMessage(role: "assistant", text: text)
        let layout = Task { try await Appendix().render([answer], resources: resources, paperSize: paperSize) }
        layouts[layoutID] = layout
        defer {
            layouts.removeValue(forKey: layoutID)
            if session == documentSession { rendering = false }
        }
        let appendix = try await withTaskCancellationHandler {
            try await layout.value
        } onCancel: {
            layout.cancel()
        }
        try Task.checkCancellation()
        guard session == documentSession else { return }
        try appendPages(appendix, to: current, jumpToNewPage: atEnd)
        status = ""
    }

    private func appendPages(_ appendix: PDFDocument, to current: PDFDocument, jumpToNewPage: Bool) throws {
        let reading = captureBookmark(current)
        let readingIndex = reading.map { current.index(for: $0.page) } ?? 0
        let bookmarkIndex = bookmark.map { current.index(for: $0.page) }
        let firstAnswerIndex = current.pageCount
        guard let existing = current.dataRepresentation(), let merged = PDFDocument(data: existing) else {
            throw ReaderError("无法读取文档。")
        }
        for index in 0..<appendix.pageCount {
            if let page = appendix.page(at: index) { merged.insert(page, at: merged.pageCount) }
        }
        // Rebuild page ownership for PDFKit accessibility after merging pages.
        guard let data = merged.dataRepresentation(), let restored = PDFDocument(data: data) else {
            throw ReaderError("无法生成临时页面。")
        }

        jumpToken += 1
        if let saved = bookmark, let index = bookmarkIndex, let rebound = restored.page(at: index) {
            bookmark = (rebound, saved.point)
        }
        let scale = pdf.scaleFactor
        let autoScales = pdf.autoScales
        pdf.document = restored; pageCount = restored.pageCount
        if autoScales { pdf.autoScales = true } else { pdf.scaleFactor = scale }
        matches = []; searchStatus = ""

        if jumpToNewPage, let firstAnswer = restored.page(at: firstAnswerIndex) {
            pdf.go(to: firstAnswer)
        } else if let reading, let target = restored.page(at: readingIndex) {
            pdf.go(to: PDFDestination(page: target, at: reading.point))
        }
        updatePage()
    }

}

struct PDFSurface: NSViewRepresentable {
    let reader: Reader
    func makeNSView(context: Context) -> PDFView { reader.pdf }
    func updateNSView(_ view: PDFView, context: Context) {}
}
struct Thumbnails: NSViewRepresentable {
    let reader: Reader
    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView(); view.pdfView = reader.pdf; view.thumbnailSize = NSSize(width: 90, height: 120)
        view.backgroundColor = .windowBackgroundColor; return view
    }
    func updateNSView(_ view: PDFThumbnailView, context: Context) { view.pdfView = reader.pdf }
}

struct ReaderView: View {
    @ObservedObject var reader: Reader
    @FocusState var focusSearch: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Button(action: reader.choosePDF) { Image(systemName: "folder") }.help("打开 PDF · ⌘O").keyboardShortcut("o")
                Button { reader.showThumbnails.toggle() } label: { Image(systemName: "sidebar.left") }.help("页面缩略图")
                VStack(alignment: .leading, spacing: 2) {
                    Text(reader.url?.deletingPathExtension().lastPathComponent ?? "QuietReader").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("READING ROOM").font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索文档", text: $reader.search).textFieldStyle(.plain).frame(width: 105).focused($focusSearch)
                        .onSubmit { reader.find(next: !reader.searchStatus.isEmpty) }
                        .onChange(of: reader.search) { _, _ in reader.searchStatus = "" }
                    if !reader.searchStatus.isEmpty { Text(reader.searchStatus).font(.caption2).foregroundStyle(.secondary) }
                }.padding(7).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                Button { reader.pdf.zoomOut(nil) } label: { Image(systemName: "minus.magnifyingglass") }.help("缩小")
                Button { reader.pdf.autoScales = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("适合窗口")
                Button { reader.pdf.zoomIn(nil) } label: { Image(systemName: "plus.magnifyingglass") }.help("放大")
                Divider().frame(height: 16)
                if reader.deskCameraEnabled && reader.deskPasteTest {
                    Button { reader.photographDesk() } label: { Image(systemName: "camera") }.help("测试：拍一张桌面照片，仅贴到文末预览")
                }
                Button(action: reader.toggleEnd) {
                    HStack(spacing: 4) {
                        Image(systemName: reader.atEnd ? "bookmark" : "text.bubble")
                        Text(reader.atEnd ? "返回书签" : "文末搜索").font(.system(size: 12, weight: .medium))
                    }.foregroundStyle(reader.atEnd ? Color.accentColor : Color.primary)
                }.help(reader.atEnd ? "回到刚才的阅读位置 · ⌘J" : "记住当前位置并跳到文末搜索 · ⌘J")
                    .keyboardShortcut("j").disabled(reader.url == nil)
                    .accessibilityLabel(reader.atEnd ? "返回书签" : "跳到文末搜索")
            }.buttonStyle(.plain).padding(.horizontal, 20).frame(height: 58)
            Divider()
            HStack(spacing: 0) {
                if reader.showThumbnails, reader.url != nil { Thumbnails(reader: reader).frame(width: 124); Divider() }
                VStack(spacing: 0) {
                    ZStack {
                        PDFSurface(reader: reader)
                        if reader.url == nil {
                            Button("打开 PDF", action: reader.choosePDF).buttonStyle(.borderedProminent)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if reader.atEnd {
                        Divider()
                        QueryBar(reader: reader)
                    }
                }
            }
            Divider()
            HStack {
                Button { reader.pdf.goToPreviousPage(nil) } label: { Image(systemName: "chevron.left") }.disabled(reader.page <= 1)
                TextField("页", text: $reader.pageInput).frame(width: 34).multilineTextAlignment(.center).textFieldStyle(.plain).onSubmit(reader.go)
                Text("/ \(reader.pageCount)").foregroundStyle(.secondary)
                Button { reader.pdf.goToNextPage(nil) } label: { Image(systemName: "chevron.right") }.disabled(reader.page >= reader.pageCount)
                Spacer()
                if !reader.error.isEmpty && !reader.atEnd { Text(reader.error).foregroundStyle(.red).lineLimit(1) }
                if reader.error.isEmpty { Text(reader.status).foregroundStyle(.secondary).lineLimit(1) }
                if reader.sending && !reader.atEnd { Button("停止", action: reader.stop) }
                Text(reader.atEnd ? "⌘J 返回书签" : "⌘J 文末搜索").foregroundStyle(.tertiary)
            }.font(.system(size: 11)).buttonStyle(.plain).padding(.horizontal, 20).frame(height: 34)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: reader.atEnd) { _, visible in if visible { focusSearch = false } }
        .background(Button("") { focusSearch = true }.keyboardShortcut("f").hidden())        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.pathExtension.lowercased() == "pdf" { Task { @MainActor in reader.open(url) } }
            }
            return true
        }
    }
}

struct QueryBar: View {
    @ObservedObject var reader: Reader
    @FocusState private var editing: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("文末搜索", text: $reader.draft)
                .textFieldStyle(.plain).focused($editing)
                .disabled(reader.sending || reader.rendering)
                .onSubmit(reader.send)
                .accessibilityLabel("文末搜索")
            if reader.sending {
                ProgressView().controlSize(.small)
                Button("停止", action: reader.stop).buttonStyle(.bordered).controlSize(.small)
            }
            if !reader.error.isEmpty {
                Text(reader.error).font(.caption).foregroundStyle(.red).lineLimit(1)
                    .help(reader.error)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor))
        .task { await Task.yield(); editing = true }
        .onChange(of: reader.sending) { _, running in if !running { editing = true } }
        .onExitCommand { reader.toggleEnd() }
    }
}
