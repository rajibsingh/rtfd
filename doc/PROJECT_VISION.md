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

- **Platform**: macOS only, targeting the latest macOS release (macOS 27 / Swift 6).
- **Distribution**: Built for eventual **Mac App Store** distribution (App Sandbox enabled with security-scoped bookmarks for user-selected project folders, Hardened Runtime, custom macOS HIG app icon, and bundled open-source acknowledgements).
- **Windowing**: Single main window for v1 (plus native macOS **Settings (`⌘,`)** and **Acknowledgements** windows; multi-window document workspaces deferred to a later release).
- **Look & Feel**: Clean native macOS Human Interface Guidelines (HIG) design with automatic system light/dark mode. No customizable typography; reading width adapts naturally to the right-hand file view pane size.
- **Offline-First Network Policy**: All app functionality, file management, and Markdown/diagram/math rendering run strictly locally with zero telemetry, cloud sync, or remote scripts. The **only** permitted network access is fetching remote images (`https://`) referenced inside Markdown documents (plus handing off clicked `https://` links to the user's default macOS browser).
- **Performance**: Native SwiftUI application prioritizing speed, low CPU utilization, and low memory footprint.
- **Scope Boundary**: No CLI integration planned at this stage.

## User Interface

`rtfd` uses a **two-pane interface** in a single main window with per-project tabs.

### Left Pane — Project Explorer
- Displays user-added project root folders **sorted alphabetically**, separated by clear visual dividers between projects.
- **Single Active Project Accordion**: Only the currently active project is expanded ("open") with its subfolders and documents visible; all other projects are displayed collapsed ("closed"). Selecting a closed project expands it, collapses the previous project, and switches the right pane to that project's tab workspace.
- The list of added projects and each project's **expanded directory state** are **persisted across app launches** (following standard macOS Finder outline behavior—collapsing a parent preserves its expanded descendants for when you reopen it). Stale/deleted/empty directories are automatically pruned from saved state after tree scans, and removing a project clears its saved directory state so `workspace.json` stays uncluttered.
- For the active project, displays a **live-updating, filtered folder tree** (arbitrarily deep) showing only subfolders that contain supported documentation file types (with manual refresh available via **`View > Refresh Explorer` (`⌘R`)**).
- **Directory Pruning**: Automatically skips hidden folders (e.g., `.git`) and `.gitignore`d / common build and dependency folders (e.g., `node_modules`, `build`, `.build`, `DerivedData`, `venv`) by default so only the project's own documentation is shown.
- **Project Management**:
  - Right-clicking a blank area in the **explorer pane** offers **Add Project…**
  - A toolbar **`+`** button and **`File > Add Project…` (`⇧⌘O`)** menu item also add a new project.
  - Right-clicking a project root offers **Reveal in Finder**, **Relink Project Folder…** (when moved/unavailable), and **Remove Project** (removes from explorer only, never deletes disk files).
- **File & Folder Operations**:
  - Right-clicking a **project root**, **folder**, or **file** (targeting that file's parent folder) supports **New File…**, **New Folder…**, **Reveal in Finder**, **Rename…**, and **Move to Trash…**.
  - **New File…** presents a creation sheet with a dynamic **File Type** picker populated from `DocumentFormatRegistry`'s creatable formats (showing *Markdown (`.md`)* initially, scaling automatically as new creatable filetypes are added).
  - **Move to Trash…** displays a confirmation dialog and moves items to the **macOS Trash** (recoverable via Finder).
  - Newly created empty folders remain visible in the Explorer during the current session until populated or until app restart, even though empty folders are otherwise hidden by the filter.

### Right Pane — Document View & Per-Project Tabs
- Clicking a file within the active project opens it in a **new tab**—or **refocuses the existing tab** if that file is already open in the active project.
- Switching to a different project switches the right pane to that project's own tab workspace. Returning to a previously opened project **restores its previously open tabs**.
- Each project's **open tabs** (and each Markdown tab's current view mode) **persist across app launches**.
- Duplicate filenames across open tabs automatically display their disambiguating parent folder path.
- **Native macOS Unsaved-State Indicators**:
  - **Window Close Button & Window Menu**: Sets `NSWindow.isDocumentEdited` whenever any open document has unsaved edits or an unresolved conflict, showing the standard macOS dark dot inside the red close button and bullet in the **Window** menu.
  - **Window Titlebar**: Displays the active document's filename with a native macOS document proxy icon / `⌘`-click path menu (`NSWindow.representedURL`, dimmed while edited) and an `"Edited"` subtitle (or `"Edited — Conflict"` when conflicted).
  - **Tab Bar**: Displays the standard macOS filled dirty dot inside the tab's close-button slot (switching to `×` on hover), plus an orange warning triangle for external conflicts. Undoing back to the last-saved content clears all unsaved indicators immediately.
- **Markdown View**:
  - Newly opened Markdown files default to **Formatted view**.
  - Provides a toolbar toggle and keyboard shortcut (**`⌘/`**) to switch between **formatted** (read-only) and **raw text** (editable) views.
  - **"Edit Here" Context Menu**: Right-clicking anywhere in formatted preview shows **Edit Here** at the top of the native context menu (alongside useful standard items like *Copy* and *Look Up*, with irrelevant browser items like *Reload* removed). Selecting **Edit Here** switches to raw text view, focuses the editor, places the cursor at the clicked source position (or block start for Mermaid diagrams, LaTeX blocks, or images), and scrolls it into view.
- **PDF View (v2)**: Displays PDF documents with zooming, selection, and annotation tools.

## Core Capabilities

### Markdown Support (v1 / v1.1)
- **Editing**: Full editing in raw text view (formatted view is read-only).
  *(Note: WYSIWYG editing inside formatted view is intentionally out of scope to keep editing fast, predictable, and safe alongside agentic tools.)*
- **Rendered Features** *(local bundled renderer in `WKWebView`)*:
  - CommonMark + GitHub Flavored Markdown (headings, emphasis, strikethrough, lists, task lists, tables, blockquotes, links, syntax-highlighted code blocks with a hover-revealed top-right copy button).
  - **Images**: Local project images and remote `https://` images.
  - **Mermaid diagrams** *(lazy-loaded on demand only when a document contains Mermaid blocks)*.
  - **YAML frontmatter** *(collapsible metadata card)*.
  - **LaTeX math** *(inline and display math via bundled KaTeX)*.
- **Link Handling**:
  - **Relative local links** to supported documents open in a new tab (or refocus the existing tab if already open in the active project), supporting `#fragment` anchors.
  - **External web links** (`http://` / `https://` / `mailto:`) open in the user's default macOS browser.

### Core `vi` Keybindings (User Preference — v1.1)
- Configured in native macOS **Settings (`⌘,`)** via an *"Enable vi keybindings"* toggle persisted in `UserDefaults`.
- **Raw Text Editor**: Core vi modal editing—Normal, Insert, Visual, and Visual-Line modes; numeric counts (`5j`, `3dd`); motions (`h/j/k/l`, `w/b/e`, `0/^/$`, `gg/G`, `f/F/t/T`, `Ctrl+D`/`Ctrl+U`); edits (`i/I/a/A/o/O`, `x`, `D`, `C`, `J`, `d`/`c`/`y` + motion, `dd`/`cc`/`yy`, `p/P`, `u`, `Ctrl+R`); basic text objects (`iw`/`aw`, `i"`/`a"`, `i'`/`a'`, `` i` ``/`` a` ``, `i(`/`a(`, `i[`/`a[`, `i{`/`a{`); `/` search (`n`/`N`); block cursor in Normal/Visual; and a subtle bottom mode bar (`NORMAL` / `INSERT` / `VISUAL`).
- **Initial Mode**: Starts in **Normal mode** when entering raw text view generally (`⌘/` or opening a raw tab), and starts in **Insert mode** when entering via **"Edit Here"**.
- **Formatted View**: When vi mode is enabled, `j`/`k`, `Ctrl+D`/`Ctrl+U`, `gg`/`G`, and `/` (`n`/`N`) scroll and search in the formatted preview.

### Auto-Save, Explicit Save & External File Change Behavior
Because `rtfd` is designed to work alongside agentic coding tools modifying files on disk, saving and reloading follow strict safety rules so neither user edits nor external agent edits are silently lost:

1. **Auto-Save Trigger**: When editing in raw text view, `rtfd` automatically saves changes to disk after a short typing pause (1.5 seconds) and when switching tabs, switching projects, toggling source view, or closing/unfocusing the window.
2. **Explicit Save & Save As**:
   - **`File > Save` (`⌘S`)**: Always enabled whenever an editable document is active; flushes immediately using the pre-write conflict check. If the active file has an unresolved external conflict, `⌘S` surfaces a conflict resolution dialog (**Reload from Disk** vs. **Keep Local Changes**) rather than silently overwriting.
   - **`File > Save As…` (`⇧⌘S`)**: Opens a native `NSSavePanel` to save a copy to a chosen path/filename (opening it in a tab and refreshing the Explorer if saved inside the active project).
3. **Pre-Write Conflict Check**: Before flushing an auto-save or `⌘S` save to disk, `rtfd` verifies that the file on disk has not changed since the last synced snapshot (comparing modification timestamp, file size, and SHA-256 content hash). It **never** silently overwrites a newer external edit.
4. **External Change with No Unsaved Local Edits**: When an agent or external tool modifies an open file on disk and the editor buffer is clean, `rtfd` **automatically reloads** the updated file immediately.
5. **External Change with Unsaved Local Edits**: When an external change occurs while the user has unflushed local edits (or is detected during the pre-write check), `rtfd` pauses auto-save for that file and displays an inline conflict banner asking whether to **Reload from Disk** or **Keep Local Changes** (or **Discard & Close** / **Save Local Copy** if deleted externally).
6. **Live Explorer Updates**: Filesystem additions, renames, and deletions by external tools automatically update the Explorer sidebar while preserving its filtered view.

### PDF Support (v2)
- Native viewing with zooming and text selection.
- Annotations: **highlights**, **notes**, and **bookmarks**, saved **directly to the PDF file** using standard PDF annotation and outline structures.

### Search & Navigation
- **Active Document Search**: In-document find (`⌘F`, plus `/` in vi mode) for the currently active document in both raw text and formatted views.
- **Tab Navigation**: `⌘W` (Close Tab), `⇧⌘[` / `⇧⌘]` (Previous / Next Tab), and right-click tab context menus (*Close Tab*, *Close Other Tabs*).

## Milestones & Future Formats

- **v1.0 (Completed)**: Single-window multi-project Explorer (alphabetical accordion, `.gitignore`/hidden pruning, create/rename/trash), persisted per-project tab workspaces, full Markdown viewing/editing (GFM, Mermaid, YAML frontmatter, LaTeX math, local + remote images, relative + external links, conflict-safe auto-save, live reload, active-document search), custom macOS HIG app icon, and App Sandbox Release archive.
- **v1.1 (Completed)**: **"Edit Here"** right-click preview-to-source jump, optional **Core `vi` keybindings** (Settings `⌘,`, raw editor modal editing + formatted preview navigation), Explorer **New File…** with dynamic filetype picker on roots/folders/files, **`File > Save` (`⌘S`)** (conflict-prompting) + **`File > Save As…` (`⇧⌘S`)**, **native macOS unsaved-state indicators** (`NSWindow.isDocumentEdited` close-button dot, titlebar proxy icon & `"Edited"` subtitle, close-slot tab dirty dot), **persisted Explorer directory expansion** (Finder-style outline restoration with automatic stale-path pruning), and **hover-revealed code-block copy buttons** in formatted Markdown preview.
- **v2 (Planned)**: PDF viewing (zooming, selection, search) and annotations (highlights, notes, bookmarks saved directly to the PDF file).
- **Future**: Multi-window support and additional document formats (`.txt`, `.docx`).

## Implementation Reference

Detailed phase checklists, the post-v1 code review refactoring log, and v1.1 deliverables are maintained in [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md).

# Feature Wishlist
1. New Task windows are opened up in the center of the screen. This is easy to lose on a sufficiently large screen; this window should be opened up closer to the location of the main window.

