# Architecture

## Core Principles

1. **Native macOS SwiftUI Application**: Built natively in Swift 6 and SwiftUI targeting macOS 27, adhering to macOS HIG with automatic system light/dark mode and pane-driven reading width.
2. **Speed & Resource Efficiency**: Prioritize fast startup, low CPU usage, and low memory footprint—including deferred WebKit initialization, lazy-loaded Mermaid, single-`WKWebView` reuse across tabs, off-main-actor filesystem/sync I/O, zero-allocation UTF-8 `.gitignore` matching, and clean-buffer eviction for inactive projects.
3. **Pragmatic Reuse**: Use Apple system frameworks (`SwiftUI`, `AppKit`, `WebKit`, `PDFKit`, `CryptoKit`, `CoreServices`, `UniformTypeIdentifiers`) and mature local libraries rather than custom reimplementations unless custom code yields clear wins in complexity, memory, or performance.
4. **Offline-First & App Store Sandboxed**: Target **Mac App Store** distribution with **App Sandbox** and **Hardened Runtime** enabled. All Markdown parsing, syntax highlighting, LaTeX math, and Mermaid rendering run strictly from app-bundled local assets (`Renderer.bundle`) with zero telemetry or cloud services. Outbound network access is permitted solely to load remote `https://` images referenced inside Markdown documents.
5. **Format Extensibility & Testable Core**: Pure domain logic lives in a local Swift Package (`Packages/RTFDCore`) for fast headless Swift Testing (`swift test`), with supported formats abstracted behind `DocumentFormat` / `DocumentFormatRegistry` (`Markdown` in v1 → `PDF` in v2 → `.txt`, `.docx` in future).

## Milestones & Functional Scope

- **v1.0 & v1.1 — Markdown Workspace *(Implemented)***:
  - Single main window with alphabetical single-active-project Explorer, persisted security-scoped project roots, `.gitignore` + hidden-folder pruning, live `FSEvents` updates, and Explorer CRUD (New File with dynamic filetype picker across roots/folders/files, New Folder pinned in session, Rename, Reveal in Finder, Trash Delete).
  - Persisted per-project tab workspaces (duplicate-tab refocusing, project switching with clean-buffer eviction, tab cycling shortcuts).
  - Markdown formatted viewer (default on open, single reused `RTFDWebView` with bundled GFM/frontmatter/syntax/KaTeX and lazy-loaded Mermaid, local + remote `https://` images, relative/external links, **"Edit Here"** right-click source jump, formatted-view vi navigation, and `Cmd+F` Find bar).
  - Markdown raw text editor (`RTFDTextView` subclass of `NSTextView`, toggled via toolbar or `Cmd+/`) with native `Cmd+F` Find Bar, optional **Core `vi` keybindings** (`ViKeyEngine`, Settings `⌘,`), conflict-safe debounced auto-save, `File > Save` (`⌘S`, conflict-prompting), and `File > Save As…` (`⇧⌘S`).
- **v2 — PDF Support *(Planned)***:
  - Native PDF viewing via Apple `PDFKit` (`PDFView` / `PDFDocument`) with zooming, text selection, in-document search, and highlights, notes, and bookmarks saved directly back into the `.pdf` file.
- **Future**:
  - Multi-window support and additional formats: plain text (`.txt`) and Word documents (`.docx`).

## App Sandbox & Persistence Architecture

Because `rtfd` targets the **Mac App Store**:
- **Entitlements** (`rtfd/rtfd.entitlements`):
  - `com.apple.security.app-sandbox = true`
  - `com.apple.security.files.user-selected.read-write = true`
  - `com.apple.security.files.bookmarks.app-scope = true`
  - `com.apple.security.network.client = true` *(used strictly for remote `https://` images in formatted Markdown; all remote scripts, stylesheets, fonts, frames, and `fetch`/`XHR` calls are blocked by the WebView CSP).*
- **Security-Scoped Bookmarks** (`BookmarkManager`):
  - When a user adds or relinks a project root via `NSOpenPanel`, `rtfd` preserves the original security-scoped `URL` and stores an app-scoped bookmark (`URL.bookmarkData(options: .withSecurityScope)`).
  - On app launch, bookmarks are resolved, refreshed if stale, and activated (`startAccessingSecurityScopedResource()`), with clean `stopAccessingSecurityScopedResource()` teardown on project removal.
- **Persisted Workspace & Preferences State**:
  - `WorkspacePersistence` (`RTFDCore`) atomically writes `workspace.json` in Application Support containing added project roots (sorted in-place alphabetically in `WorkspaceStore`), `activeProjectID`, per-project `TabSession` state (`openTabs` as project-relative paths, `activeTabID`, per-tab `viewMode`), and per-project `expandedFolders` (sorted, deduplicated, omitting empty sets/ephemeral empty folders/removed projects, and pruned against the live filtered tree on scan). Missing files are pruned gracefully on restore.
  - `AppPreferences` persists user preferences (such as `viKeybindingsEnabled`) in `UserDefaults`.

## Modular Component Architecture

### 1. `RTFDCore` Swift Package (`Packages/RTFDCore`)
Pure, platform-independent Swift 6 library with headless unit tests (38 tests across 13 suites):
- `DocumentFormat` & `DocumentFormatRegistry`: extensible format registry exposing `supportedExtensions`, `defaultExtension`, `canCreateNew`, and `creatableFormats`.
- `WorkspaceModels` & `WorkspacePersistence`: `ProjectRecord`, `DocumentTab`, `TabSession` (open/refocus, close, rename/delete path sync, tab cycling, duplicate-filename disambiguation), and versioned JSON snapshot persistence.
- `RelativePathUtilities`: shared pure-Swift path validation, ancestor generation, prefix rebasing, parent-directory extraction, and basename slicing.
- `GitIgnoreMatcher` & `FilteredTreeBuilder`: zero-allocation UTF-8 glob matching (pre-encoded pattern bytes on `Rule`, nested `.gitignore` scoping) and async directory traversal using `.skipsHiddenFiles` with graceful handling of unreadable subdirectories.
- `MarkdownFrontmatterParser`, `MarkdownPathResolver`, & `MarkdownSourceMapper`: YAML frontmatter extraction with exact `bodyUTF16Offset`, traversal-safe relative path resolution, and preview-click-to-source UTF-16 cursor mapping.
- `DocumentSyncEngine`: `FileSnapshot` (`mtime`, `fileSize`, `SHA-256`) and conflict-safe `load`, `saveIfUnchanged`, `forceSave`, and `evaluateExternalChange` primitives.
- `Vi/` (`ViTypes`, `ViBufferScanner`, `ViKeyEngine`): pure-Swift Core `vi` state machine operating on UTF-16 offsets (Normal, Insert, Visual, Visual-Line, `/` search, counts, motions, operators, basic text objects) with a zero-copy `NSString` overload.

### 2. Application Shell & Workspace Coordinators (`rtfd/App`, `rtfd/Workspace`)
- **Scenes & Menus (`RTFDApp`)**: Single main `Window("rtfd")` (`NavigationSplitView`), native macOS `Settings` (`⌘,`), and `Window("Acknowledgements")` displaying bundled MIT/BSD notices. `WindowDocumentStateBridge` synchronizes `NSWindow.isDocumentEdited` (close-button dirty dot & Window-menu bullet) and `NSWindow.representedURL` (titlebar proxy icon & `⌘`-click path menu), paired with `.navigationTitle` / `.navigationSubtitle` (`"Edited"` / `"Edited — Conflict"`) and native close-slot tab dirty dots in `DocumentTabBarView`.
- **`WorkspaceStore` & `WorkspacePanelPresenter`**: Lean `@MainActor @Observable` coordinator split across focused domain extensions (`+Projects`, `+Tabs`, `+Documents`, `+Explorer`), managing project records (kept sorted in-place), security-scoped bookmarks (released cleanly via `stopAll()` on terminate), workspace persistence, `TabSession` mutations, and `AppPreferences`, with AppKit open/save panels isolated in `WorkspacePanelPresenter`.
- **`DocumentSyncController`**: Dedicated `@MainActor @Observable` owner of per-tab `DocumentBuffer` metadata with `@ObservationIgnored` live/last-synced text tables (preventing per-keystroke SwiftUI view invalidations while retaining CoW undo-to-clean detection), lazy off-main-actor loading, 1.5s debounced off-main-actor auto-save, `FSEvents` external-change verification, conflict resolution, and **clean-buffer eviction** for inactive projects on project switch.
- **`ProjectExplorerController`**: Dedicated `@MainActor @Observable` owner of the active project's filtered tree, folder expansion state, `sessionPinnedEmptyFolders`, `ProjectFileWatcher` lifecycle, debounced tree refreshes, and Explorer file/folder CRUD.

### 3. Project Explorer & Live Filesystem Watching (`rtfd/Explorer`)
- **`ExplorerPaneView` & `NameEntrySheet`**: Alphabetical single-active-project accordion with dividers, recursive disclosure tree, missing-folder recovery, Trash confirmation alert, and reusable creation/rename sheet with dynamic File Type picker.
- **`ProjectFileWatcher`**: Top-level nonisolated `FSEventStream` (`0.25s` coalesced latency on a background utility `DispatchQueue`, retained via `FSEventStreamContext` `retain`/`release` callbacks) that filters hidden and dependency paths off the main actor before dispatching batches back to `@MainActor`.

### 4. Markdown Subsystem (`rtfd/Markdown`, `rtfd/Resources/Renderer.bundle`)

#### Raw Text Editor (`MarkdownTextEditorView` & `RTFDTextView`)
- AppKit `RTFDTextView` (`NSTextView` subclass) wrapped in `NSViewRepresentable` with monospace typography, disabled smart substitutions (preserving Markdown syntax), per-tab undo isolation, native macOS Find Bar (`⌘F`), and `EditorNavigationRequest` jump/scroll handling for **"Edit Here"**.
- Integrates `ViKeyEngine` when `preferences.viKeybindingsEnabled` is enabled, rendering a block cursor in Normal/Visual modes and a subtle native bottom status bar (`NORMAL` / `INSERT` / `VISUAL` / `/search`), starting in Normal mode generally and Insert mode on **"Edit Here"**.

#### Formatted Viewer (`ReusableMarkdownWebViewController`, `RTFDWebView`, `RTFDAssetSchemeHandler`)
- **Single Reused `RTFDWebView` & Deferred Boot**: Reuses one `WKWebView` subclass across all formatted tabs and defers loading `rtfd-asset://bundle/index.html` until the first formatted render. `MarkdownFormattedView` coalesces updates via a single `RenderTrigger`, and `RenderKey` uses zero-copy UTF-8 `SHA-256` hashing.
- **Bundled Local Rendering Stack (`Renderer.bundle`)**:
  - `marked` v15.0.7 (configured once at boot), `highlight.js` v11.11.1 (skipping `highlightAuto` on unlabeled code blocks), `KaTeX` v0.16.21 (+ 20 local WOFF2 fonts, O(1) early return for non-math docs), and **`Mermaid` v11.4.1 lazy-loaded dynamically** only when a document contains `.mermaid` blocks.
  - Stamps `data-rtfd-offset` / `data-rtfd-length` onto top-level blocks during render, wraps code blocks (excluding Mermaid diagrams) in `.rtfd-code-block` with a hover-revealed top-right copy button routed via `WKScriptMessageHandler` (`rtfdCopyCode` → `NSPasteboard.general`), and exposes `window.rtfdLocateClick(x, y)` (for **Edit Here**) and `window.rtfdViScroll(command)` (for formatted-view vi navigation).
- **Strict CSP & Single-Source-of-Truth Asset Serving**:
  - CSP: `default-src 'none'; script-src rtfd-asset:; style-src rtfd-asset: 'unsafe-inline'; font-src rtfd-asset:; img-src rtfd-asset: https: data:;`
  - `RTFDAssetSchemeHandler` serves `rtfd-asset://bundle/...` from `Renderer.bundle` and resolves `rtfd-asset://project/?ref=...` local images strictly inside the active security-scoped project root via `MarkdownPathResolver`, executing file reads off `@MainActor` with per-task cancellation tracking.
- **Context Menu, Link Routing & Search**:
  - `RTFDWebView.willOpenMenu(_:with:)` inserts **Edit Here** at the top of the native context menu while preserving useful standard items (*Copy*, *Look Up*, etc.) and stripping browser-only items (*Reload*).
  - Relative document links open/refocus tabs in `rtfd` (with `#fragment` scrolling); `http(s)://` / `mailto:` links open via `NSWorkspace.shared.open(_:)`.
  - In-document search (`⌘F`, or `/` in vi mode) uses `WKWebView.find(_:configuration:)` with a lightweight floating macOS find bar overlay.

#### Auto-Save & External Conflict Safety Protocol
1. **Disk Snapshot Tracking**: Each loaded document records `(mtime, fileSize, sha256Hex)` via `DocumentSyncEngine`.
2. **Debounced & Explicit Save**: Edits schedule a 1.5s off-main-actor auto-save; tab/project switches, source toggles, close, and app resign/terminate flush synchronously. `File > Save` (`⌘S`) triggers an immediate save or surfaces a conflict resolution alert if a conflict is active.
3. **Pre-Write Verification**: Compares live disk snapshot against `lastSyncedSnapshot` before writing—never silently overwriting external edits. Writes record a 1.5s self-write guard.
4. **External Change Evaluation (`FSEvents`)**: Runs off `@MainActor` (with a fast-path `(fileSize, mtime)` skip for unaffected open tabs on broader structural repo events). Clean buffers auto-reload seamlessly; dirty buffers pause auto-save and display `DocumentConflictBannerView`.

### 5. PDF Subsystem (v2 Planned)
- Built on Apple `PDFKit` (`PDFView` / `PDFDocument`) for hardware-accelerated rendering, smooth zooming, text selection, and native in-document search.
- Highlights and notes saved as standard `PDFAnnotation` objects and bookmarks as `PDFOutline` entries directly inside the `.pdf` file, sharing `DocumentSyncEngine`'s pre-write safety check.
