# QuietReader

A small native macOS PDF reader with a search box embedded at the end of the document. Queries run the locally installed **Codex CLI** with your existing ChatGPT login; QuietReader has no API endpoint, model setting or Keychain access. Written in Swift using PDFKit and SwiftUI. KaTeX is the only bundled third-party library, with its MIT license retained.

## Use

Open a PDF with **⌘O** or drag it into the window. **⌘F** focuses the in-document PDF search at the top. The footer supports page entry and the toolbar has thumbnails and zoom controls.

**文末搜索 (⌘J)**: the first press bookmarks the page shown in the page bar and the in-page position, scrolls to the end of the document and focuses the search box docked under the last page. At the end the same button reads **返回书签**; ⌘J (or Esc) returns to the exact bookmark, and this can be repeated. Opening another PDF clears the bookmark.

Type a query and press Return. The answer is typeset as temporary pages at the end of the displayed PDF, using the page size of its last original page. The search box stays compact. Stop cancels the request or discards a pending answer. The source PDF is never modified. Closing the document or quitting clears the temporary pages. New queries and answers are not saved as local chat history. Older versions’ history files are left in place.

Desk View capture is currently disabled.

## Codex CLI

Each typed submit runs one `codex -a never exec --json --ephemeral --sandbox read-only --skip-git-repo-check --ignore-user-config --color never -` process (argument array, no shell) in an empty temporary directory. Stdin is exactly the text typed for that submit: no system prompt, PDF text, page image or history. `OPENAI_API_KEY`/`CODEX_API_KEY` are removed from the child's environment so the ChatGPT login is used. CLI internals (reasoning, tool and usage events) are never displayed; only agent messages and a short error reason are.

The CLI is found, in order, from `QUIETREADER_CODEX` or the `codexPath` default, `PATH`, `~/.nvm/versions/node/*/bin` (newest first), `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.npm-global/bin`, `~/.volta/bin`, `~/.bun/bin`. The CLI's own folder is put on the child's `PATH` so the npm shim can find `node`. Usage counts against the ChatGPT/Codex plan.

## Build and test

Apple Silicon, macOS 14+, Xcode command-line tools:

```sh
sh build.sh
sh test.sh
```

`test-codex.sh` uses fake `codex` scripts to assert exact stdin, arguments, a single call per submit, isolated working directory, errors/exit codes, cancellation of the whole process tree and the lookup order. It never runs the real CLI. `test.sh` (legacy API client, no longer used by the app) uses a localhost mock server and dummy keys.

`build.sh` creates `build/QuietReader.app` and `build/QuietReader.zip`. It signs in a temporary local directory to avoid iCloud Finder metadata. If the existing LockIn local signing identity is present (it unlocks that signing keychain), it uses that identity; otherwise it uses ad-hoc signing.

Quit QuietReader before replacing the installed app:

```sh
ditto --norsrc --noextattr build/QuietReader.app "$HOME/Applications/QuietReader.app"
```

## References

- The application is original source; the bundled KaTeX license is in `Resources/KaTeX/LICENSE`.

## PDF rendering check

Run `sh test-appendix.sh` without accessing credentials or making API calls. It checks temporary multi-page rendering, exclusion of old questions/answers, unchanged source PDF bytes, JSON-only persistence, and reopening without answer pages. See [RESEARCH.md](RESEARCH.md) for inspected open-source implementations and native printing details.
