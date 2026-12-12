# Project Vision

## Overview & Problem Statement

`rtfd` is a native macOS documentation hub built for a single developer working across multiple software projects with complex documentation. Juggling documentation across separate Markdown viewers (such as Typora or Marked), PDF readers, and scattered windows becomes unwieldy—especially when agentic coding tools are actively generating and modifying project documentation on disk.

`rtfd` solves this by providing a fast, lightweight, offline-first central workspace for viewing, maintaining, and editing documentation across projects.

## Target User & Primary Workflow

- **Primary User**: A developer managing multiple local repositories simultaneously.
- **Primary Workflow**:
  - Keeping multiple project roots open in one place to browse `README` files, `docs/` directories, and reference documentation.
  - Seamlessly switching between projects in a focused single window while preserving each project's open document tabs.
  - Reviewing, navigating, and editing documentation maintained jointly by the developer and agentic coding tools.

## Platform, Distribution & Constraints

- **Platform**: macOS only, targeting the latest macOS release.
- **Distribution**: Built for eventual **Mac App Store** distribution (App Sandbox enabled with security-scoped bookmarks for user-selected project folders).
- **Windowing**: Single main window for v1 (multi-window support deferred to a later release).
- **Look & Feel**: Clean native macOS Human Interface Guidelines (HIG) design with automatic system light/dark mode. No customizable typography; reading width adapts naturally to the right-hand file view pane size.
- **Offline-First Network Policy**: All app functionality, file management, and Markdown/diagram/math rendering run strictly locally with zero telemetry, cloud sync, or remote scripts. The **only** permitted network access is fetching remote images (`https://`) referenced inside Markdown documents (plus handing off clicked `https://` links to the user's default macOS browser).
- **Performance**: Native SwiftUI application prioritizing speed, low CPU utilization, and low memory footprint.
- **Scope Boundary**: No CLI integration planned at this stage.

## User Interface

`rtfd` uses a **two-pane interface** in a single main window with per-project tabs.

### Left Pane — Project Explorer
- Displays user-added project root folders **sorted alphabetically**, separated by clear visual dividers between projects.
- **Single Active Project Accordion**: Only the currently active project is expanded ("open") with its subfolders and documents visible; all other projects are displayed collapsed ("closed"). Selecting a closed project expands it, collapses the previous project, and switches the right pane to that project's tab workspace.
- The list of added projects is **persisted across app launches**.
- For the active project, displays a **live-updating, filtered folder tree** (arbitrarily deep) showing only subfolders that contain supported documentation file types.
- **Directory Pruning**: Automatically skips hidden folders (e.g., `.git`) and `.gitignore`d / common build and dependency folders (e.g., `node_modules`, `build`, `.build`, `DerivedData`, `venv`) by default so only the project's own documentation is shown.
- **Project Management**:
  - Right-clicking a blank area in the **explorer pane** offers **Add Project…**
  - A toolbar **`+`** button and **`File > Add Project…`** menu item also add a new project.
  - Right-clicking a project root offers **Remove Project** to remove it from the explorer (without deleting files on disk).
- **File & Folder Operations**:
  - Right-clicking within a project supports **creating**, **renaming**, and **deleting** Markdown files and folders.
  - **Delete** displays a confirmation dialog and moves items to the **macOS Trash** (recoverable via Finder).
  - Newly created empty folders remain visible in the Explorer during the current session until populated or until app restart, even though empty folders are otherwise hidden by the filter.

### Right Pane — Document View & Per-Project Tabs
- Clicking a file within the active project opens it in a **new tab**—or **refocuses the existing tab** if that file is already open in the active project.
- Switching to a different project switches the right pane to that project's own tab workspace. Returning to a previously opened project **restores its previously open tabs**.
- Each project's **open tabs** (and each Markdown tab's current view mode) **persist across app launches**.
- **Markdown View**:
  - Newly opened Markdown files default to **Formatted view**.
  - Provides a toolbar toggle and keyboard shortcut (**`Cmd+/`**, matching Typora's source-mode toggle without colliding with macOS's built-in `Cmd+E` *Use Selection for Find*) to switch between **formatted** (read-only) and **raw text** (editable) views.
- **PDF View (v2)**: Displays PDF documents with zooming, selection, and annotation tools.

## Core Capabilities

### Markdown Support (v1)
- **Editing**: Full editing in raw text view (formatted view is read-only).
  *(Note: WYSIWYG editing inside formatted view is intentionally out of scope for v1 to keep editing fast, predictable, and safe alongside agentic tools.)*
- **Rendered Features** *(local bundled renderer in `WKWebView`)*:
  - CommonMark + GitHub Flavored Markdown (headings, emphasis, strikethrough, lists, task lists, tables, blockquotes, links, syntax-highlighted code blocks).
  - **Images**: Local project images and remote `https://` images.
  - **Mermaid diagrams**.
  - **YAML frontmatter**.
  - **LaTeX math**.
- **Link Handling**:
  - **Relative local links** to supported documents open in a new tab (or refocus the existing tab if already open in the active project).
  - **External web links** (`http://` / `https://`) open in the user's default macOS browser.

### Auto-Save & External File Change Behavior
Because `rtfd` is designed to work alongside agentic coding tools modifying files on disk, saving and reloading follow strict safety rules so neither user edits nor external agent edits are silently lost:

1. **Auto-Save Trigger**: When editing in raw text view, `rtfd` automatically saves changes to disk after a short typing pause (e.g., 1–2 seconds) and when switching tabs, switching projects, or closing/unfocusing the window.
2. **Pre-Write Conflict Check**: Before flushing an auto-save to disk, `rtfd` verifies that the file on disk has not changed since the last synced snapshot (comparing modification timestamp and content hash). It **never** silently overwrites a newer external edit.
3. **External Change with No Unsaved Local Edits**: When an agent or external tool modifies an open file on disk and the editor buffer is clean, `rtfd` **automatically reloads** the updated file immediately.
4. **External Change with Unsaved Local Edits**: When an external change occurs while the user has unflushed local edits (or is detected during the pre-write check), `rtfd` pauses auto-save for that file and warns the user, asking whether to **Reload from Disk (discard local changes)** or **Keep Local Changes** (overwriting disk on next save).
5. **Live Explorer Updates**: Filesystem additions, renames, and deletions by external tools automatically update the Explorer sidebar while preserving its filtered view.

### PDF Support (v2)
- Native viewing with zooming and text selection.
- Annotations: **highlights**, **notes**, and **bookmarks**, saved **directly to the PDF file** using standard PDF annotation and outline structures.

### Search & Navigation
- **Active Document Search**: In-document find (`Cmd+F`) for the currently active document (in both raw text and formatted views).

## Milestones & Future Formats

- **v1 (MVP)**: Single-window multi-project Explorer (alphabetical accordion, `.gitignore`/hidden pruning, create/rename/trash), persisted per-project tab workspaces, and full Markdown viewing/editing (GFM, Mermaid, YAML frontmatter, LaTeX math, local + remote images, relative + external links, conflict-safe auto-save, live reload, and active-document search).
- **v2**: PDF viewing (zooming, selection, search) and annotations (highlights, notes, bookmarks saved directly to the PDF file).
- **Future**: Multi-window support and additional document formats (`.txt`, `.docx`).

## v1 Implementation Plan

The full step-by-step engineering plan and verification checklists are maintained in [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md). High-level phases for v1 (targeting macOS 27 / Xcode 27 / Swift 6):

1. **Phase 1 — Scaffolding, App Sandbox & Core Shell**: Initialize Xcode project + `RTFDCore` Swift Package, configure Mac App Store App Sandbox entitlements, `DocumentFormat` registry, and single-window `NavigationSplitView` shell with menu/toolbar commands (`+`, `Cmd+/`).
2. **Phase 2 — Project Registry, Bookmarks & Filtered Explorer**: Persist projects via security-scoped bookmarks, build the alphabetical single-active-project accordion, implement async `.gitignore`/hidden-folder pruning, and add Explorer CRUD (New File, New Folder pinned in session, Rename, Trash Delete).
3. **Phase 3 — Per-Project Tab Workspace & Raw Editor**: Implement persisted per-project `TabSession` switching (with duplicate-tab refocusing) and the AppKit `NSTextView` raw Markdown editor with native `Cmd+F` Find Bar.
4. **Phase 4 — Offline-First Formatted Viewer (`WKWebView`)**: Bundle local GFM/frontmatter, syntax highlighting, KaTeX, and Mermaid assets served via custom `WKURLSchemeHandler` + strict CSP (`https:` images allowed), reuse a single `WKWebView` across tabs, route local/external links, and wire up `Cmd+F` search.
5. **Phase 5 — Live FS Watching, Auto-Save & Agentic Conflict Safety**: Add `FSEvents` live Explorer/file monitoring and `DocumentSyncEngine` (snapshot-verified debounced auto-save, seamless clean auto-reload, and dirty-buffer conflict prompts).
6. **Phase 6 — Polish, Profiling & App Store Readiness**: Profile startup/CPU/memory in Instruments, polish HIG edge cases, bundle library attributions, and validate App Sandbox archive for the Mac App Store.


## Feature Wishlist
1. Right clicking on a markdown document in preview in the doc pane, context menu gives an option to "edit here" which will toggle the window to raw text mode and put cursor where the user clicked in the document.