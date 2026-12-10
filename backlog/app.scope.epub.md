# Swag Scope EPUB Viewer Backlog

EPUB book navigation, layout, and reading position.

### app.scope.epub.001 — Complete EPUB print-page tracking, cue highlighting, and lazy opening

- Evidence: print-page list entries already select spine fragments through the outline. The
  viewer still needs inline `epub:type="pagebreak"` and `role="doc-pagebreak"` tracking, and
  authored Media Overlay audio follows fragments without highlighting its active cue. Opening
  prepares every package member before showing the first chapter. History and the single return
  bookmark are session-only; the current spine position is app-owned and resumable.
- Next: compare print-page labels and active marking with the existing outline before deciding
  on a dedicated control. Highlight the fragment during authored Media Overlay playback. Defer
  package extraction only once relative CSS, image, font, and note dependencies resolve safely.
- Done when: print-page tracking covers EPUB 2/3 list labels and inline markers where declared,
  Media Overlays visually track their authored fragments, and opening can defer unrelated members
  while preserving navigation, resume, read-only access, and playback of authored audio only.
- Related: app.scope.archive.001

### app.scope.epub.002 — Complete EPUB spreads, typography, and stylesheet resources

- Evidence: `planSpreads` handles fixed-page hints and direction, but the panel still presents one
  spine item. Linked CSS loses its base for `background-image`; the view supports only one
  centered, contained image. Line spacing, EPUB embedded fonts, vertical writing, and ruby layout
  remain unavailable. Paged layout falls back to Flow for tables, floats, positioned content,
  nested scrolling regions, and oversized replacements.
- Next: display the planner's left/right pair without coupling logical spine positions to display
  slots. Add the first-page offset preference and per-spine rendition refinements. Preserve linked
  stylesheet bases for background images without changing the document base used by `<img>`.
  Add background position, repeat, size, and layers, then licensed `@font-face` fixtures with
  package-root confinement, format/obfuscation checks, and face lifetime coverage. Cover line
  spacing, vertical block/inline axes, glyph orientation, ruby, and CJK page progression.
- Done when: spread links, search, resume, and visit history retain their logical targets; stylesheet
  image requests stay offline and package-confined; licensed font and CJK goldens cover rendering,
  hit testing, and search geometry; and unsupported paged content retains an explicit Flow fallback.
- Related: app.scope.epub.001, app.scope.viewers.003
