# rtfd

A fast, offline-first, native macOS SwiftUI application for browsing, reading, and editing documentation across multiple software projects.

Designed for a developer juggling multiple repositories and working alongside agentic coding tools, `rtfd` provides a single lightweight workspace for `README`s, `docs/` folders, and reference documentation—without scattered viewer windows, cloud accounts, or telemetry.

## Key Capabilities

- **Multi-Project Explorer**: Manage multiple local project roots sorted alphabetically (persisted across launches). Only the active project is expanded at a time—showing a live-updating, filtered folder tree that skips hidden and `.gitignore`d/dependency folders and supports creating, renaming, and trashing Markdown files and folders.
- **Per-Project Tab Workspaces**: Opening a file opens a new tab (or refocuses it if already open). Clicking another project collapses the previous project, expands the new one, and switches to that project's persisted tab workspace.
- **Markdown Viewing & Editing (v1)**: Opens in formatted view by default with a quick toggle (`Cmd+/`) to raw text editing (with conflict-safe macOS auto-save). Supports CommonMark, GitHub Flavored Markdown, Mermaid diagrams, YAML frontmatter, LaTeX math, local and remote images, relative file links, external web links, and automatic reload for external agentic edits.
- **PDF Viewing & Annotation (v2)**: Fast native PDF viewing with zooming, text selection, and highlights, notes, and bookmarks saved directly to the PDF file.
- **Native macOS HIG & App Store Ready**: Clean macOS design with automatic system light/dark mode, built in SwiftUI for the latest macOS with App Sandbox support and a priority on speed, low CPU, and low memory usage.

## Documentation

- [Project Vision](doc/PROJECT_VISION.md) — product goals, user workflows, UI specification, auto-save/reload rules, and milestones.
- [Architecture](doc/ARCHITECTURE.md) — technical principles, App Sandbox design, offline WebView rendering, filesystem/auto-save protocol, and component boundaries.
- [Implementation Plan](doc/IMPLEMENTATION_PLAN.md) — phased v1 build roadmap, module layout, and verification checklists.
