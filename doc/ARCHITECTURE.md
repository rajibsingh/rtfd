# Architecture

## Core Principles

1. **Native macOS SwiftUI Application**: Built natively in Swift and SwiftUI targeting the latest version of macOS, adhering to macOS HIG with automatic system light/dark mode and pane-driven reading width.
2. **Speed & Resource Efficiency**: Prioritize fast startup, low CPU usage, and low memory footprint—including reusing WebKit views across tabs and scanning/expanding only the active project on demand.
3. **Pragmatic Reuse**: Use Apple system frameworks (`SwiftUI`, `AppKit`, `WebKit`, `PDFKit`, `UniformTypeIdentifiers`) and mature local libraries rather than custom reimplementations unless custom code yields clear wins in complexity, memory, or performance.
4. **Offline-First & App Store Sandboxed**: Target **Mac App Store** distribution with **App Sandbox** enabled. All Markdown parsing, syntax highlighting, LaTeX math, and Mermaid rendering run strictly from app-bundled local assets with zero telemetry or cloud services. Outbound network access is permitted solely to load remote `https://` images referenced inside Markdown documents.
5. **Format Extensibility**: Abstract supported file types (`DocumentFormat`), Explorer filtering, and right-pane viewers behind a protocol/registry so formats roll out cleanly (`Markdown` in v1 → `PDF` in v2 → `.txt`, `.docx` in future).

## Milestones & Functional Scope

- **v1 — Markdown Workspace**:
  - Single main window with alphabetical single-active-project Explorer, persisted project roots, `.gitignore` + hidden-folder pruning, live `FSEvents` updates, and create/rename/trash operations.
  - Persisted per-project tab workspaces (clicking an open file refocuses its tab; switching projects collapses the previous project, expands the new one, and restores its tabs across both project switches and app launches).
  - Markdown formatted viewer (default on open, local bundled `WKWebView` supporting CommonMark, GFM, Mermaid, YAML frontmatter, LaTeX math, local + remote `https://` images, relative file links, and external browser links) + raw text editor (`NSTextView`, toggled via toolbar button or `Cmd+/`) with conflict-safe macOS auto-save.
  - Active-document search (`Cmd+F`) in both text and formatted views.
- **v2 — PDF Support**:
  - Native PDF viewing via Apple `PDFKit` (`PDFView` / `PDFDocument`) with zooming, text selection, in-document search, and highlights, notes, and bookmarks saved directly back into the `.pdf` file.
- **Future**:
  - Multi-window support and additional formats: plain text (`.txt`) and Word documents (`.docx`).

## App Sandbox & Persistence Architecture

Because `rtfd` targets the **Mac App Store**:
- **Entitlements**:
  - `com.apple.security.app-sandbox = true`
  - `com.apple.security.files.user-selected.read-write = true`
  - `com.apple.security.files.bookmarks.app-scope = true`
  - `com.apple.security.network.client = true` *(used strictly for remote `https://` images in formatted Markdown; all other remote subresources such as scripts, stylesheets, and fonts are blocked via `WKContentRuleList` / CSP).*
- **Security-Scoped Bookmarks**:
  - When a user adds a project root via `NSOpenPanel`, `rtfd` stores a security-scoped bookmark (`URL.bookmarkData(options: .withSecurityScope)`) in local Application Support storage.
  - On app launch, bookmarks are resolved and activated (`startAccessingSecurityScopedResource()`), granting read/write access to all subfolders and files within each added project root.
- **Persisted Workspace State**:
  - Persisted locally as a lightweight JSON store in Application Support containing:
    - Added project roots (sorted alphabetically in UI by folder name, storing `id`, `displayName`, `bookmarkData`).
    - `activeProjectID`.
    - Per-project `TabSession` state (`openTabs` as project-relative paths, `activeTabID`, per-tab `viewMode` defaulting to `.formatted`).
  - On restore, tabs whose backing files no longer exist on disk are pruned gracefully.

## High-Level Component Architecture

### 1. Shell & Per-Project Tab Workspace
- **Single-Window Two-Pane Shell**: macOS `NavigationSplitView` (`Window` / single main window scene in v1) with clean HIG toolbar (`+` button to add project, formatted/text view toggle), `File > Add Project…` menu command, `View > Toggle Source View` (`Cmd+/`), and Explorer context menus.
- **Project Accordion & Tab Coordinator**:
  - Projects render alphabetically in the Explorer with clear separators. Only `activeProjectID` is expanded; selecting another project updates `activeProjectID`, collapses the previous project, expands the selected one, and immediately swaps the right pane to the selected project's `TabSession`.
  - Opening a file (from the Explorer or via a relative Markdown link) checks whether its canonical file URL is already open in the active project's `TabSession`: if so, it focuses that tab; otherwise, it appends and activates a new tab in `.formatted` mode.

### 2. Project Explorer, Pruning & Filesystem Watching
- **Filtered Tree Builder**:
  - Scans the active project root asynchronously off the main thread (inactive collapsed projects do not require eager tree traversal on launch, keeping startup fast and memory low).
  - Skips hidden directories (names starting with `.`, such as `.git`) and common build/dependency directories (`node_modules`, `build`, `.build`, `DerivedData`, `venv`, `.venv`, `target`, `dist`), plus parses `.gitignore` rules inside the project root.
  - Retains only directories that contain at least one supported file (arbitrarily deep), pruning empty branches—with an in-memory `sessionPinnedEmptyFolders` set so newly created folders remain visible during the current session until populated or until app restart.
- **Explorer CRUD Operations**:
  - Right-click context menus support **New Markdown File**, **New Folder**, **Rename**, and **Delete**.
  - **Delete** requires user confirmation and uses `FileManager.default.trashItem(at:resultingItemURL:)` to move items safely to the macOS Trash.
  - Renaming or trashing a file automatically updates or closes any matching open tab in the project's `TabSession`.
- **Live Filesystem Watching**:
  - Uses macOS `FSEvents` (`FSEventStreamCreate`) on the active project root with coalesced latency to update the filtered tree incrementally on external additions, renames, or deletions—avoiding polling and keeping idle CPU near zero.

### 3. Markdown Subsystem (v1)

#### Raw Text Editor
- AppKit `NSTextView` wrapped in `NSViewRepresentable` for responsive editing, standard macOS text shortcuts, undo/redo, and the native macOS Find Bar (`Cmd+F`).

#### Formatted Viewer (Bundled Local `WKWebView`)
- **Rendering Stack**:
  - Renders Markdown into styled local HTML matching macOS system light/dark mode (`prefers-color-scheme` + HIG typography/colors) and adapting fluidly to pane width.
  - Bundles all rendering assets locally inside the app bundle (zero CDN dependencies): Markdown/GFM + YAML frontmatter parser (Swift-side `swift-markdown` or bundled JS renderer), syntax highlighter, **KaTeX** (LaTeX math), and **Mermaid** (diagrams).
- **Content Security Policy & Asset Serving**:
  - Serves bundled JS/CSS assets and local project images via a custom `WKURLSchemeHandler` (e.g., `rtfd-asset://`) constrained strictly to the app bundle and the active project's security-scoped root.
  - Enforces a strict Content Security Policy (CSP) allowing `img-src 'self' rtfd-asset: https: data:` while blocking remote scripts, stylesheets, fonts, frames, and `fetch`/`XHR` calls.
  - Intercepts link clicks (`WKNavigationDelegate`):
    - Relative links to local supported documents resolve against the current file's directory and open/focus a tab in `rtfd`.
    - External `http://` / `https://` links are handed off to the default macOS browser via `NSWorkspace.shared.open(_:)`.
- **Memory & CPU Optimization for `WKWebView`**:
  - Reuses a **single `WKWebView`** instance for the active formatted tab rather than allocating one `WKWebView` per open tab, swapping rendered document content and restoring per-tab scroll position on tab switch.
- **Find in Formatted View**:
  - Integrates `Cmd+F` using `WKWebView.find(_:configuration:)` with a native SwiftUI/AppKit find bar overlay.

#### Auto-Save & External Conflict Safety Protocol
Designed specifically for concurrent edits by the user and agentic coding tools:
1. **Disk Snapshot Tracking**: Each open document records its last-synced `(mtime, fileSize, sha256Hash)` upon load or save.
2. **Debounced Auto-Save**: Editing marks the in-memory buffer dirty and schedules an auto-save timer (1–2s debounce), also triggered on tab switch, project switch, or window resign/close.
3. **Pre-Write Verification**: Before writing, `rtfd` compares current disk metadata/hash against the last-synced snapshot:
   - **Match (no external change)**: Atomically writes the file, updates the last-synced snapshot, and records a brief self-write guard so the file watcher ignores its own write event.
   - **Mismatch (external change occurred while user had unsaved edits)**: Aborts auto-save, pauses further auto-saves for this tab, and presents a conflict prompt (**Reload from Disk** vs. **Keep Local Changes**).
4. **External Change Notification (`FSEvents` / `DispatchSource`)**:
   - Checks disk metadata/hash against last-synced snapshot (ignoring self-writes).
   - If the in-memory buffer is **clean**: silently reloads the file content and refreshes the active text/formatted view while preserving scroll position where possible.
   - If the in-memory buffer is **dirty**: triggers the conflict prompt (**Reload from Disk** vs. **Keep Local Changes**).

### 4. PDF Subsystem (v2)
- Built on Apple `PDFKit` (`PDFView` / `PDFDocument`) for hardware-accelerated rendering, smooth zooming, text selection, and native in-document search.
- **Embedded PDF Annotations**:
  - Highlights and notes are written as standard `PDFAnnotation` objects directly into the `PDFDocument` and saved back to the `.pdf` file.
  - Bookmarks are persisted via standard PDF outline entries (`PDFOutline`) / PDF-embedded bookmarks in the `.pdf` file.
  - Shares the same external-change safety check before writing back to disk.
