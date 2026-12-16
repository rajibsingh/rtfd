# Implementation Plan (v1 & v1.1 — Markdown Workspace)

This plan translates [PROJECT_VISION.md](PROJECT_VISION.md) and [ARCHITECTURE.md](ARCHITECTURE.md) into phased, testable milestones targeting **macOS 27 (Xcode 27, Swift 6)** with **Mac App Store App Sandbox** support from day one.

---

## Repository & Module Layout

```text
rtfd/
├── rtfd.xcodeproj                     # macOS SwiftUI app target (App Sandbox enabled, v1.1.0)
├── Packages/
│   └── RTFDCore/                      # Pure Swift 6 package (38 unit tests across 13 suites)
│       ├── Package.swift
│       ├── Sources/RTFDCore/          # DocumentFormat, WorkspaceModels/Persistence, GitIgnoreMatcher,
│       │                              # FilteredTreeBuilder, RelativePathUtilities, DocumentSyncEngine,
│       │                              # MarkdownFrontmatterParser, MarkdownPathResolver,
│       │                              # MarkdownSourceMapper, Vi/ (ViTypes, ViBufferScanner, ViKeyEngine)
│       └── Tests/RTFDCoreTests/
├── rtfd/                              # macOS App target
│   ├── App/                           # RTFDApp, ContentView, WindowDocumentStateBridge,
│   │                                  # AppPreferences, SettingsView, AcknowledgementsView
│   ├── Workspace/                     # WorkspaceStore (+Projects/+Tabs/+Documents/+Explorer),
│   │                                  # WorkspacePanelPresenter, BookmarkManager, DocumentBuffer,
│   │                                  # DocumentSyncController
│   ├── Explorer/                      # ExplorerPaneView, ProjectExplorerController, ProjectFileWatcher, NameEntrySheet
│   ├── Markdown/                      # MarkdownTextEditorView, RTFDTextView, MarkdownFormattedView,
│   │                                  # ReusableMarkdownWebViewController, RTFDWebView, RTFDAssetSchemeHandler,
│   │                                  # DocumentTabBarView, DocumentConflictBannerView
│   ├── Resources/
│   │   ├── Assets.xcassets/           # Stacked-books macOS HIG AppIcon (16x16..1024x1024) & AccentColor
│   │   └── Renderer.bundle/           # Bundled offline HTML/CSS/JS, marked, highlight.js, KaTeX (+fonts),
│   │                                  # lazy-loaded Mermaid, and LICENSES.md
│   └── rtfd.entitlements              # App Sandbox + user-selected read/write + bookmarks + network.client
└── doc/
    ├── PROJECT_VISION.md
    ├── ARCHITECTURE.md
    └── IMPLEMENTATION_PLAN.md
```

Keeping pure logic (`RTFDCore`) in a local Swift Package allows fast headless unit tests (`swift test`) alongside Xcode app tests (`xcodebuild test`).

---

## Phase 1: Project Scaffolding, App Sandbox & Core Shell *(Completed)*

**Goal**: Runnable sandboxed macOS SwiftUI shell with menu commands, toolbar controls, and core format abstractions.

- [x] Initialize Git repository with standard macOS/Xcode/SwiftPM `.gitignore`.
- [x] Create `Packages/RTFDCore` Swift Package with Swift 6 strict concurrency enabled.
- [x] Create `rtfd.xcodeproj` targeting macOS 27.0 with `rtfd.entitlements`:
  - `com.apple.security.app-sandbox = true`
  - `com.apple.security.files.user-selected.read-write = true`
  - `com.apple.security.files.bookmarks.app-scope = true`
  - `com.apple.security.network.client = true` *(strictly for remote `https://` images in formatted Markdown)*
- [x] Define `DocumentFormat` protocol/registry in `RTFDCore` (registering `.md` and `.markdown` for v1, extensible for `.pdf`, `.txt`, `.docx`).
- [x] Build single-window `NavigationSplitView` shell adhering to macOS HIG:
  - Toolbar `+` button to add a project.
  - Toolbar segmented/toggle control for Formatted vs. Raw Text view.
  - `File > Add Project…` command and `View > Toggle Source View` (`Cmd+/`).
  - Clean empty states (no projects added; project selected with no open tabs).

**Verification**:
- `xcodebuild` builds cleanly under App Sandbox with zero concurrency warnings.
- `swift test` runs and passes `RTFDCoreTests`.

---

## Phase 2: Project Registry, Security-Scoped Bookmarks & Filtered Explorer *(Completed)*

**Goal**: Add/remove persisted projects, alphabetical single-active-project accordion, `.gitignore`/hidden pruning, and Explorer file/folder CRUD.

- [x] Implement `BookmarkManager` to create, persist, resolve, and activate (`startAccessingSecurityScopedResource`) security-scoped bookmarks for user-selected folders, with graceful handling if a folder was moved or deleted.
- [x] Implement `WorkspaceStore` persisting JSON state in Application Support (projects, `activeProjectID`, and per-project `TabSession` state).
- [x] Wire up **Add Project…** (`NSOpenPanel` choosing directories) from:
  - Explorer blank-area right-click context menu.
  - Toolbar `+` button.
  - `File > Add Project…` menu command.
- [x] Wire up **Remove Project** from project root context menu (removes from explorer only, never deletes disk files).
- [x] Build the Explorer sidebar:
  - Alphabetical ordering (case-insensitive by folder name) with clear visual dividers between projects.
  - **Single-active-project accordion**: only `activeProjectID` is expanded; selecting another project collapses the previous one and expands the newly active project.
- [x] Implement `FilteredTreeBuilder` in `RTFDCore` (async off main thread):
  - Skips hidden directories (`.git`, etc.) and common dependency/build folders (`node_modules`, `build`, `.build`, `DerivedData`, `venv`, `.venv`, `target`, `dist`).
  - Parses and honors `.gitignore` rules within each project root.
  - Retains only branches containing supported document files, plus an in-memory `sessionPinnedEmptyFolders` set for newly created empty folders.
- [x] Implement Explorer CRUD context menus within the active project:
  - **New Markdown File…** (creates `.md` file and opens it in a new tab).
  - **New Folder…** (creates folder and pins it visible for the current session).
  - **Rename…** (updates disk and any matching open tab path).
  - **Delete…** (confirmation alert → `FileManager.default.trashItem(at:resultingItemURL:)`, closing matching open tabs).

**Verification**:
- Unit tests in `RTFDCoreTests` for `.gitignore` matching, hidden/dependency pruning, empty-branch pruning, and pinned empty folders.
- Manual test: add 3 projects, restart app, verify alphabetical order, single-open accordion, bookmark access after relaunch, and Trash deletion.

---

## Phase 3: Per-Project Tab Workspace & Raw Markdown Editor *(Completed)*

**Goal**: Full per-project tab management and fast AppKit-backed raw Markdown editing with native find.

- [x] Implement `TabSession` coordinator per project:
  - Clicking a file in the Explorer opens a new tab (defaulting to `.formatted` view) or **refocuses the existing tab** if already open in the active project.
  - Switching projects immediately swaps the right pane to that project's `TabSession` and restores previously open tabs on return.
  - Persist open tabs (project-relative paths), active tab ID, and per-tab view mode across app launches; prune missing files cleanly on restore.
  - Standard tab strip UI (title, close button, dirty/conflict indicator, `Cmd+W` to close active tab).
- [x] Build `MarkdownTextEditorView` (`NSViewRepresentable` wrapping `NSTextView`):
  - Native macOS text editing, undo/redo, monospace/system editing ergonomics, automatic light/dark mode colors, pane-adaptive wrapping.
  - Native macOS Find Bar (`Cmd+F`) enabled via `usesFindBar = true`.
- [x] Connect toolbar toggle and `Cmd+/` shortcut to switch the active Markdown tab between `.formatted` and `.rawText`.

**Verification**:
- Open distinct tab sets in two projects, switch back and forth, relaunch app, and verify exact tab and view-mode restoration.
- Verify duplicate-tab refocusing, editing responsiveness, and `Cmd+F` find bar in raw text view.

---

## Phase 4: Local Bundled Formatted Markdown Viewer (`WKWebView`) *(Completed)*

**Goal**: Rich, fast, offline-first formatted Markdown view reusing a single `WKWebView` per window.

- [x] Assemble pinned local web assets in `rtfd/Resources/Renderer.bundle/` (bundled in app, zero CDN dependencies):
  - HTML template + macOS HIG CSS (`prefers-color-scheme: light/dark`, fluid width matching pane size).
  - Markdown/GFM + YAML frontmatter rendering pipeline (`marked` v15.0.7 + Swift `MarkdownFrontmatterParser` with collapsible frontmatter card).
  - Local syntax highlighter (`highlight.js` v11.11.1).
  - Local **KaTeX** (v0.16.21 JS, CSS, and 20 local WOFF2 fonts) for inline and block LaTeX math.
  - Local **Mermaid** (v11.4.1) bundle for offline diagram rendering (theme-matched to light/dark mode).
- [x] Implement `RTFDAssetSchemeHandler` (`rtfd-asset://`) serving:
  - Bundled renderer assets from `Bundle.main`.
  - Local relative images strictly scoped inside the active project's security-scoped root (rejecting path traversal outside project root).
- [x] Enforce strict Content Security Policy (CSP) on rendered HTML:
  - `default-src 'none'; script-src rtfd-asset:; style-src rtfd-asset: 'unsafe-inline'; font-src rtfd-asset:; img-src rtfd-asset: https: data:;`
  - Permits remote `https://` images while blocking all remote scripts, stylesheets, fonts, frames, and `fetch`/`XHR` requests.
- [x] Implement `ReusableMarkdownWebViewController`:
  - Maintains a **single shared `WKWebView`** instance for the window's active formatted tab.
  - Swaps content smoothly on tab/project switch and tracks/restores per-tab vertical scroll position.
- [x] Implement `WKNavigationDelegate` and script link interception:
  - Relative links to local supported documents resolve against the current document directory and open/refocus a tab in the active project.
  - External `http://` / `https://` links open in the default macOS browser via `NSWorkspace.shared.open(_:)`.
- [x] Implement active-document search (`Cmd+F`) in formatted view using `WKWebView.find(_:configuration:)` with a lightweight native macOS find bar overlay (next/previous match, dismiss on `Esc`).

**Verification**:
- Kitchen-sink Markdown test fixture verifying: headings, tables, task lists, strikethrough, syntax-highlighted code blocks, YAML frontmatter, inline + block LaTeX math, Mermaid diagrams (flowchart/sequence), local images, remote `https://` images, relative `.md` links (opening/refocusing tabs), external `https://` links (opening browser), light/dark mode toggling, and `Cmd+F` search.

---

## Phase 5: Live Filesystem Watching, Auto-Save & Agentic Conflict Safety *(Completed)*

**Goal**: Seamless collaboration with agentic coding tools modifying documentation on disk without data loss or polling overhead.

- [x] Implement `DocumentSyncEngine` in `RTFDCore`:
  - Tracks last-synced `FileSnapshot` (`mtime`, `fileSize`, `sha256Hash`) for each open document.
  - Debounced auto-save (1.5s typing pause) plus immediate flush on tab switch, project switch, and window resign/close.
  - **Pre-write verification**: compares live disk snapshot against last-synced snapshot before writing.
    - Unchanged on disk → atomic write, update snapshot, set brief self-write guard.
    - Changed on disk → abort write, pause auto-save for that tab, surface conflict state.
- [x] Implement `ProjectFileWatcher` using `FSEvents` (`FSEventStreamCreate`) on the active project root (coalesced latency, zero polling):
  - Incrementally refreshes the active project's filtered Explorer tree when external tools add, rename, or delete files/folders.
  - Notifies open tabs when their backing file changes on disk (filtering self-writes):
    - Clean buffer → automatic reload + formatted/raw view refresh preserving scroll position.
    - Dirty buffer → pause auto-save and show inline conflict banner (**Reload from Disk** vs. **Keep Local Changes**).

**Verification**:
- Unit tests in `RTFDCoreTests` covering every state transition in `DocumentSyncEngine` (clean reload, dirty conflict, pre-write race detection, keep-local overwrite, reload-discard).
- End-to-end test using a shell script to simulate an agent editing an open file (clean vs. dirty) and adding/deleting files while `rtfd` is open.

---

## Phase 6: Polish, Performance Profiling & Mac App Store Readiness *(Completed)*

**Goal**: Verify speed, low resource usage, HIG ergonomics, and App Store compliance.

- [x] Performance & memory optimization:
  - Fast cold launch (only active project scanned eagerly; inactive collapsed projects deferred).
  - Near-zero idle CPU (`FSEvents` coalesced utility-queue watching with off-main-actor filtering of `.git`/dependency trees; zero polling).
  - Bounded memory footprint (single shared `WKWebView` reused across all formatted tabs; `RenderKey` uses 32-byte `SHA-256` digest rather than duplicating full Markdown strings; `Phase6PerformanceTests` verifies fast pruning of large dependency trees; final Release `rtfd.app` bundle is **4.1 MB** including all bundled renderer assets).
- [x] Edge-case & UX polish:
  - Missing/moved project folder recovery UI (Relink / Remove) + `View > Refresh Explorer` (`Cmd+R`) + **Reveal in Finder** across projects, folders, files, and unreadable-file error views.
  - Unreadable/non-UTF-8 file error states with Retry & Reveal in Finder actions.
  - Keyboard shortcuts, VoiceOver accessibility labels/values, and macOS HIG spacing/dividers.
- [x] Mac App Store readiness:
  - Full MIT / BSD-3-Clause open-source license attributions bundled in `Renderer.bundle/LICENSES.md` and surfaced via `rtfd > Acknowledgements…`.
  - Release archive (`xcodebuild -configuration Release archive`) validated cleanly with Hardened Runtime, App Sandbox entitlements (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`), version `1.0.0`, and zero Swift compiler/concurrency warnings.

---

## Post-v1 Code Review & Refactoring Pass *(Completed)*

A post-v1 code review evaluated the codebase (~4,415 LOC) for **modularity**, **code duplication**, and **memory/CPU efficiency**. All findings below were implemented and verified:

### Findings & Actions

#### 1. Modularity
- [x] **Split `WorkspaceStore` (1,095 lines → 630 lines) into focused collaborators**: Extracted `DocumentSyncController` (buffers, lazy loading, off-main-actor auto-save & external-change checks, clean-buffer eviction, conflict resolution) and `ProjectExplorerController` (filtered tree state, `FSEvents` watcher, debounced tree refresh, Explorer file/folder CRUD), reducing `WorkspaceStore` to a lean top-level coordinator for projects, bookmarks, persistence, and `TabSession`s.
- [x] **Extracted `NameEntrySheet` out of `ExplorerPaneView.swift`** into a standalone reusable view component (`rtfd/Explorer/NameEntrySheet.swift`).

#### 2. Eliminating Code Duplication
- [x] **Unified relative path resolution in Swift**: Removed duplicated `resolveProjectRelativePath` from `renderer.js`; local Markdown image paths are resolved inside `RTFDAssetSchemeHandler` using `RTFDCore`'s tested `MarkdownPathResolver`.
- [x] **Centralized path-rebasing, ancestor-path, and filename-validation helpers** in `RTFDCore` (`RelativePathUtilities`), eliminating duplication between `TabSession` and Explorer folder state.
- [x] **Deduplicated `WorkspaceStore` boilerplate**: Extracted `presentFolderPicker(title:prompt:)`, `mutateActiveSession(_:)`, and `ensureSupportedExtension(for:)`.
- [x] **Deduplicated HTTP response creation** in `RTFDAssetSchemeHandler`.

#### 3. Minimizing Memory & CPU Usage
- [x] **Lazy-loaded `mermaid.min.js` (2.57 MB) & deferred `WKWebView` shell boot**: Removed eager `<script>` loading of `mermaid.min.js` from `index.html` and injected it dynamically only when a document contains Mermaid blocks; deferred loading `index.html` in `ReusableMarkdownWebViewController` until the first formatted view renders.
- [x] **Moved `FSEvents` external-change hashing & auto-save disk checks off `@MainActor`**: Fast-path stat check skips unaffected open tabs on structural repo events and performs file reads + SHA-256 verification asynchronously off the main actor.
- [x] **Evicted clean `DocumentBuffer`s for inactive projects**: Releases clean in-memory document text when switching projects (retaining dirty/conflicted buffers) so memory stays bounded across multi-project sessions.
- [x] **Optimized `renderer.js` hot paths**: Configured `marked.Renderer` once, added O(1) early return and chunked array joins to `extractMathExpressions`, and skipped CPU-heavy `hljs.highlightAuto` on unlabeled fenced code blocks.
- [x] **Coalesced `MarkdownFormattedView` renders & zero-copy SHA-256**: Consolidated `.onChange` modifiers into a single `RenderTrigger` and hashed UTF-8 bytes in place without allocating a `Data(markdown.utf8)` copy.
- [x] **Eliminated per-rule/per-file allocations in `GitIgnoreMatcher` & `FilteredTreeBuilder`**: Pre-stored UTF-8 pattern bytes on `GitIgnoreMatcher.Rule`, sliced basenames in pure Swift (no `NSString` bridge), and passed `.skipsHiddenFiles` to `contentsOfDirectory`.
- [x] **Kept `projects` sorted in-place** on load/add/relink instead of re-sorting on every SwiftUI body read.

---

## v1.1 Feature Enhancements Plan *(Completed)*

Following the v1 release and code review pass, all four developer-ergonomics features for v1.1 have been implemented and verified:

### Feature A: Explorer "New File…" with Dynamic Filetype Picker
- [x] Extend `DocumentFormat` in `RTFDCore` with `defaultExtension: String` and `canCreateNew: Bool` (`DocumentFormatRegistry.creatableFormats`).
- [x] Update `ExplorerPaneView` context menus so **New File…** is available on project roots, folders, and files (creating inside the clicked file's parent folder).
- [x] Upgrade `NameEntrySheet` to display a format picker (showing Markdown `.md` initially, scaling automatically as new creatable formats are registered) and route creation through `ProjectExplorerController` using the chosen format's extension.

### Feature B: File Menu `Save` (`⌘S`) & `Save As…` (`⇧⌘S`)
- [x] Keep `File > Save` (`⌘S`) enabled whenever an editable document is active; flush immediately via `DocumentSyncController` and surface a conflict resolution alert (**Reload from Disk** vs. **Keep Local Changes**) if the active file has an unresolved external conflict.
- [x] Add `File > Save As…` (`⇧⌘S`) presenting `NSSavePanel` seeded with the active document's directory and filename; if saved inside the active project root, open the new file in a tab and refresh the Explorer tree.

### Feature C: "Edit Here" Context Menu in Formatted Preview
- [x] Subclass `WKWebView` (`RTFDWebView`) overriding `willOpenMenu(_:with:)` to insert **"Edit Here"** at the top of the native context menu while preserving useful standard items (Copy, Look Up, etc.) and stripping irrelevant browser items (Reload).
- [x] Annotate rendered Markdown blocks (headings, paragraphs, list items, blockquotes, code/Mermaid/math/image blocks) with source line/offset metadata in `RTFDCore` (`MarkdownSourceMapper`) / `renderer.js`, and use hit-testing + caret-range matching at the right-click point to resolve the exact target character offset in raw Markdown (or block start for Mermaid/LaTeX/images).
- [x] Transition active tab to `.rawText`, focus `NSTextView`, place the cursor at the resolved offset, scroll it into view, and enter **Insert mode** if vi keybindings are enabled.

### Feature D: Core `vi` Keybindings (User Preference)
- [x] Add `AppPreferences` (`UserDefaults`-backed `viKeybindingsEnabled`) and a macOS **Settings (`⌘,`)** scene (`SettingsView`).
- [x] Implement a pure-Swift, unit-tested `ViKeyEngine` in `RTFDCore` covering Normal, Insert, Visual, and Visual-Line modes; numeric counts; core motions (`h/j/k/l`, `w/b/e`, `0/^/$`, `gg/G`, `f/t`); edits (`i/I/a/A/o/O`, `x`, `d`/`c`/`y` + motion, `dd`/`cc`/`yy`, `p/P`, `u`, `Ctrl+R`); basic text objects (`ciw`, `ci"`, `ci(`); and `/` search (`n`/`N`).
- [x] Integrate `ViKeyEngine` into a `NSTextView` subclass (`RTFDTextView`) with a subtle bottom status bar (`NORMAL` / `INSERT` / `VISUAL` / search prompt), defaulting to Normal mode on normal raw-view entry and Insert mode on "Edit Here".
- [x] Support vi navigation & search in Formatted view (`j`/`k`, `Ctrl+D`/`Ctrl+U`, `gg`/`G`, `/`, `n`/`N`) when vi mode is enabled.

### Feature E: Native macOS Unsaved-State Indicators
- [x] Add `WindowDocumentStateBridge` (`NSViewRepresentable`) to drive `NSWindow.isDocumentEdited` (red close-button dirty dot + Window menu bullet) and `NSWindow.representedURL` (dimmable titlebar document proxy icon + `⌘`-click path menu) without replacing SwiftUI's window delegate.
- [x] Bind native `.navigationTitle` (active filename / project / `rtfd`) and `.navigationSubtitle` (`"Edited"` when dirty, `"Edited — Conflict"` when conflicted) on the main `NavigationSplitView`.
- [x] Update `DocumentTabBarView` to render the standard macOS dirty dot inside the tab close-button slot (transitioning to `×` on hover) while keeping the conflict warning badge.
- [x] Track `lastSyncedText` (CoW-shared when clean) in `DocumentBuffer` so undoing back to the saved state clears unsaved indicators immediately and cancels pending auto-save; flush all dirty tabs on resign, window close, and terminate.

### Feature F: Persisted Explorer Directory Expansion
- [x] Extend `WorkspaceSnapshot` in `RTFDCore` with backward-compatible, uncluttered `expandedFolders` serialization (deduplicated, sorted, omitting empty entries, removed projects, and omitting the key entirely when empty).
- [x] Add `ExplorerNode.prunedExpandedPaths(_:in:)` in `RTFDCore` to preserve Finder-style nested expanded descendants of collapsed parents while pruning deleted or newly filtered-out directories.
- [x] Persist expand/collapse transitions, exclude ephemeral `sessionPinnedEmptyFolders` from disk, clear state on project removal, and prune stale entries after each tree scan in `ProjectExplorerController` / `WorkspaceStore`.

### Feature G: Formatted Markdown Code-Block Copy Button
- [x] Wrap rendered code panels (excluding Mermaid diagrams) in `.rtfd-code-block` with a hover- and focus-revealed top-right SVG copy button pinned across horizontal scroll (`renderer.js` / `renderer.css`), showing a brief green checkmark confirmation on click.
- [x] Route clicks through a single delegated listener and `WKScriptMessageHandler` (`rtfdCopyCode` → `NSPasteboard.general`) in `ReusableMarkdownWebViewController`, preserving **Edit Here** source-offset mapping.

---

## Post-v1.1 Code Review & Refactoring Pass *(Completed)*

A second full-codebase review pass evaluated all 34 source files (~7,719 LOC) for **god objects**, **dead code**, **duplicated code**, **CPU/memory efficiency**, and **modular design**. All findings below were implemented and verified:

### Findings & Actions

#### 1. God Objects & Modular Design
- [x] **Split `ViKeyEngine.swift` (1,053 lines)** into `Packages/RTFDCore/Sources/RTFDCore/Vi/`: `ViTypes.swift` (value types), `ViBufferScanner.swift` (stateless UTF-16 geometry/motion/text-object/search scanner), and a focused `ViKeyEngine.swift` state machine with a zero-copy `NSString` overload.
- [x] **Split `WorkspaceStore.swift` (793 lines)** into `WorkspacePanelPresenter.swift` (AppKit `NSOpenPanel`/`NSSavePanel` UI) and domain extensions (`WorkspaceStore+Projects.swift`, `WorkspaceStore+Tabs.swift`, `WorkspaceStore+Documents.swift`, `WorkspaceStore+Explorer.swift`), reducing core `WorkspaceStore.swift` to ~180 lines.
- [x] **Separated AppKit subclasses from SwiftUI/controller wrappers**: Extracted `RTFDTextView.swift` from `MarkdownTextEditorView.swift` and `RTFDWebView.swift` from `ReusableMarkdownWebViewController.swift`.

#### 2. Dead Code & Subtle Hygiene Fixes
- [x] **Wired `BookmarkManager.stopAll()`** into `WorkspaceStore.prepareForTermination()` on `NSApplication.willTerminateNotification` so security-scoped resources release cleanly on exit.
- [x] **Removed unused `?` backward search scaffolding**: Simplified `ViMode.search(forward: Bool)` → `ViMode.search` and cleaned up `ViStatusBarView`.
- [x] **Removed dead helpers**: Deleted unused `GitIgnoreMatcher.globMatch(pattern:text:)`, `globMatchBytes(pattern:text: String.UTF8View)`, and `DocumentFormatRegistry.supportedExtensions`.
- [x] **Fixed subtle `presentSaveAsPanel` bug**: Guarded `activeProjectID` instead of falling back to `UUID()`, preventing orphaned entries in `expandedFolders`.

#### 3. Eliminating Code Duplication
- [x] **Deduplicated sync & async save paths** in `DocumentSyncController` via shared `prepareSaveJob` and nonisolated `performSave`.
- [x] **Consolidated `ExplorerPaneView` context menus** across directories and files into one menu targeting `targetParentDir`.
- [x] **Centralized `DocumentConflict` UI copy** (headlines, details, action labels, destructive role) on `DocumentConflict`, removing duplication between `ContentView` and `DocumentConflictBannerView`.
- [x] **Centralized pure-Swift path helpers**: Added `RelativePathUtilities.parentDirectory(of:)` and `basename(of: Substring)`, replacing repeated `(path as NSString).deletingLastPathComponent` bridging across `WorkspaceModels`, `MarkdownPathResolver`, `ProjectExplorerController`, `ExplorerPaneView`, and `GitIgnoreMatcher`.
- [x] **Consolidated `RTFDTextView` range clamping & selection scrolling** into `clampedRange` / `selectAndScroll`, and shared a single `editorFont` instance.

#### 4. CPU & Memory Efficiency
- [x] **Eliminated per-keystroke whole-window SwiftUI invalidations**: Moved live raw document text and last-synced text into `@ObservationIgnored` storage in `DocumentSyncController` (`liveTexts` / `lastSyncedTexts`), mutating observed `DocumentBuffer` metadata only on actual state transitions (`isDirty`, `isLoaded`, `externalRevision`, `conflict`).
- [x] **O(1) fast path in `MarkdownFrontmatterParser`**: Checks the first line for `---` before touching the document, and scans only frontmatter lines without normalizing or splitting the Markdown body (with UTF-8 byte `13` CRLF detection).
- [x] **Skipped unnecessary UTF-8 decoding & 32× `String(format:)` in `DocumentSyncEngine`**: Hashes raw `Data` first in `saveIfUnchanged` / `evaluateExternalChange` (decoding UTF-8 only on conflict or reload) and encodes SHA-256 hex via a single-pass static ASCII lookup table.
- [x] **Eliminated quadratic `O(blocks × mathTokens)` scanning in `renderer.js`**: Guarded `restoreMathExpressions` and `restoreRawTokenText` with `includes("RTFDMATHTOKEN")` and reused a single scratch `<div>` in `buildAnnotatedDocumentFragment`.
- [x] **Moved `RTFDAssetSchemeHandler` disk reads off `@MainActor`**: Loads bundled assets (including 2.57 MB `mermaid.min.js`) and local project images on detached tasks with cancellation tracking in `webView(_:stop:)`.
- [x] **Reduced O(T²) tab subtitles & FSEvent allocations**: Precomputed `TabSession.disambiguatingSubtitlesByTabID()` in O(T), hoisted `rootPrefix` and standardized paths once per FSEvent in `ProjectFileWatcher`, and used `NSTextStorage.length` directly in `RTFDTextView`.

---

## Post-v1 Roadmap (Reference)

- **v2 — PDF Support**: Register `.pdf` in `DocumentFormat`, add `PDFKit` viewer (`PDFView` / `PDFDocument`) with zooming, text selection, native search, and highlights/notes/bookmarks saved directly into the `.pdf` file via `PDFAnnotation` / `PDFOutline` (sharing `DocumentSyncEngine`'s pre-write safety check).
- **Future**: Multi-window support and additional formats (`.txt`, `.docx`).
