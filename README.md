# rtfd

A fast, offline-first, native macOS SwiftUI application for browsing, reading, and editing documentation across multiple software projects.

Designed for a developer juggling multiple repositories and working alongside agentic coding tools, `rtfd` provides a single lightweight workspace for `README`s, `docs/` folders, and reference documentation—without scattered viewer windows, cloud accounts, or telemetry.

## Key Capabilities

- **Multi-Project Explorer**: Manage multiple local project roots sorted alphabetically (persisted across launches via App Sandbox security-scoped bookmarks). Only the active project is expanded at a time—showing a live-updating (`FSEvents`), filtered folder tree that skips hidden and `.gitignore`d/dependency folders, with **New File…** (dynamic supported-filetype picker across roots, folders, and files), **New Folder…**, **Rename…**, **Reveal in Finder**, and **Move to Trash…**.
- **Per-Project Tab Workspaces**: Opening a file opens a new tab (or refocuses it if already open). Switching projects collapses the previous project, expands the new one, switches to that project's persisted tab workspace, and evicts clean buffers from inactive projects to keep memory low.
- **Markdown Viewing & Editing (v1 / v1.1)**:
  - Opens in formatted view by default (bundled local `marked`, `highlight.js`, `KaTeX`, and lazy-loaded `Mermaid` inside a single reused `WKWebView`), supporting CommonMark, GFM, YAML frontmatter, LaTeX math, Mermaid diagrams, local and remote `https://` images, relative file links, and external browser links.
  - **"Edit Here"**: Right-clicking anywhere in formatted preview offers **Edit Here** to toggle into raw text mode with the cursor placed at the clicked location (or block start for Mermaid/LaTeX/images).
  - **Conflict-Safe Editing & Saving**: Raw text editing (`NSTextView`) with debounced auto-save, `File > Save` (`⌘S`, surfacing a conflict dialog if modified externally), `File > Save As…` (`⇧⌘S`), automatic reload for clean agentic edits, and an inline conflict banner when local edits collide with external disk updates.
  - **Optional Core `vi` Keybindings**: Toggleable in macOS **Settings (`⌘,`)**—supports Normal/Insert/Visual/Visual-Line modes, counts, motions, operators, basic text objects, and `/` search in raw text view (entering Insert mode automatically on *Edit Here*), plus `j`/`k`, `Ctrl+D`/`Ctrl+U`, `gg`/`G`, and `/` (`n`/`N`) in formatted view.
- **PDF Viewing & Annotation (v2 Planned)**: Native `PDFKit` viewing with zooming, text selection, and highlights, notes, and bookmarks saved directly to the PDF file.
- **Native macOS HIG & App Store Ready**: Built in Swift 6 / SwiftUI for macOS 27 with App Sandbox entitlements, custom macOS squircle icon, open-source acknowledgements, and a ~4 MB Release bundle.

## Building & Running

- **Unit Tests (`RTFDCore`)**:
  ```zsh
  swift test --package-path Packages/RTFDCore
  ```
- **Build & Install Outside Xcode**:
  ```zsh
	cd /Users/rajibsingh/repos/rtfd
	xcodebuild -project rtfd.xcodeproj -scheme rtfd -configuration Release -derivedDataPath /tmp/rtfd-xcode-build/dd -archivePath /tmp/rtfd-xcode-build/rtfd.xcarchive CODE_SIGN_IDENTITY=- archive \
  && (osascript -e 'tell application id "com.rtfd.app" to quit' 2>/dev/null || true) \
  && sleep 1 \
  && (killall rtfd 2>/dev/null || true) \
  && rm -rf /Applications/rtfd.app \
  && ditto /tmp/rtfd-xcode-build/rtfd.xcarchive/Products/Applications/rtfd.app /Applications/rtfd.app \
  && open -a /Applications/rtfd.app \
  && rm -rf /tmp/rtfd-xcode-build
  ```

## Documentation

- [Project Vision](doc/PROJECT_VISION.md) — product goals, user workflows, UI specification, auto-save/reload rules, and milestones.
- [Architecture](doc/ARCHITECTURE.md) — technical principles, App Sandbox design, modular controllers, offline WebView & `vi` architecture, and filesystem sync protocol.
- [Implementation Plan](doc/IMPLEMENTATION_PLAN.md) — completed v1/v1.1 milestones, code review refactoring log, module layout, and v2 roadmap.
