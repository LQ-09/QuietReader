# Embedded end-of-document AI (historical notes on PDF answer pages)

Inspected on September 28, 2026. These projects were references, not installed readers or copied application code.

| Reference | Relevant approach | QuietReader implementation |
| --- | --- | --- |
| [SidePanel](https://github.com/sayuru-akash/sidepanel-max-macos) | Native SwiftUI/AppKit floating interface that opens on demand | A smaller SwiftUI overlay inside the PDF window. No second persistent sidebar; app-local Cmd-J. |
| [HotKey](https://github.com/soffes/HotKey) | System-wide shortcut registration | Inspected; unnecessary for the requested in-reader flow. Native app shortcuts avoid a dependency and extra permissions. |
| [pdf-lib PDFDocument](https://github.com/Hopding/pdf-lib/blob/master/src/api/PDFDocument.ts) | addPage delegates to insertion at the existing page count; copyPages imports external pages | Native PDFKit inserts locally rendered answer pages at document.pageCount. |
| [WebKit WKWebView API](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.h) and [WKPrintingView](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/mac/WKPrintingView.mm) | Public print operation; printing uses a background thread, while main-thread work computes page layout | Asynchronous NSPrintOperation saving a paginated PDF; local Markdown + KaTeX, print margins and CSS page-break rules. |

Superseded: the composer is now embedded under the last page (no floating panel). Historical notes follow. Questions appear in a 400-point floating composer. Cmd-J toggles it, Escape dismisses it, Cmd-Return sends. The panel closes after sending. Only completed answers are printed. Long answers span normal Letter pages, with searchable text and vector formulas. Each new exchange starts on a new appendix page.

The original PDF remains untouched. Answer pages now live only in the current PDFView's in-memory document. No augmented PDF is saved and reopening does not rebuild historical answers. Only JSON history persists; an explicit history sheet reads it. User questions are excluded from temporary document pages. A temporary WebKit print spool is deleted after rendering. The explicitly requested Homework 1 reference is a separate authored course document, not an automatic chat export.

Verification exposed two native API pitfalls: synchronous WebKit print execution generated an unbounded spool; asynchronous printing with canSpawnSeparateThread fixed it. Displaying an in-memory PDFKit merge triggered an accessibility crash in CGPDFPageCopyRootTaggedNode on macOS 26.5.1; reloading the serialized merged PDF rebuilt page ownership and fixed it. We retain accessible, selectable PDF text.

Known scope: shortcuts operate while QuietReader is active; no global overlay. Each new answer rebuilds the active conversation appendix locally. New Chat archives the old JSON and clears temporary notes. Very large book-length conversations would benefit from incremental page caching; no new caching layer is needed for the current course notes.
