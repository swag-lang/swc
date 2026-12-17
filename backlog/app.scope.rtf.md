# Swag Scope RTF Viewer Backlog

Reading and inspecting Rich Text Format documents.

Reference product: [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.rtf.001 — Decode RTF code pages and font-local encodings

- Evidence: Raw and escaped bytes support Windows-1250, 1251, 1252 and 1253, using the document
  default or the selected font’s declared code page or charset. Halite’s Czech credits preserve
  Czech, Serbian Cyrillic and Greek, and the is7z readme preserves legacy Russian text. Unicode
  `\u` and `\uc` fallback remains covered. Other single-byte and multibyte pages are still limited.
  [Halite credits](https://github.com/Eoinocal/Halite/blob/e736075d83dfee3b92b864a67e82f73715ddd873/lang/Czech.rtf)
  [Russian readme](https://github.com/KngStr/Inno-All-in-One-Setup/blob/2d5661196e67a42d07d819ad01394aa4b694b04f/Docs/is7z/readme.rtf).
- Next: compare authentic East Asian RTF and documents using additional Windows and OEM pages.
  Carry bounded multibyte decoding across raw/escaped runs and preserve their transitions through
  font changes and Unicode fallback.
- Done when: declared pages and charset switches preserve supported text, multibyte and Unicode
  fallback cases have regression fixtures, and unavailable pages are named.

### app.scope.rtf.002 — Apply RTF named styles and list catalogs

- Evidence: font/color tables and direct inline formatting are supported. The reader skips the
  stylesheet, list table and list-override table, and marks named-style references as simplified.
- Next: parse bounded named paragraph and character styles with inheritance and explicit direct
  resets, then use an authored nested list to bind saved list styles and starting values.
- Done when: named and direct styling agree with Writer where supported, nested lists preserve
  labels and reading order, and invalid cycles and unknown style references are visible.
- Related: app.scope.rtf.001

### app.scope.rtf.003 — Preserve RTF pages, table geometry and saved annotations

- Evidence: `page` produces a separator and each `trowd` starts a simple row table. Header,
  footer, footnote, annotation and `fldinst` destinations are skipped. Embedded PNG/JPEG and
  saved display text can already be read without interpreting object or field instructions.
- Next: compare a paginated RTF with changing margins and a multi-row table in Writer. Stage
  supported page dimensions, repeated text slots and table bounds, then expose notes and field
  results at their authored positions.
- Done when: supported page starts, table cell bounds and spans, headers, footers, footnotes and
  field results remain readable in order, and unsupported destinations have a local notice.
- Related: app.scope.rtf.002, app.scope.viewers.002

### app.scope.rtf.006 — Use alternate font names from RTF font tables

- Evidence: the RTF license shipped with Gpg4win declares Nimbus Mono L with `\falt Courier New`
  for its title and Nimbus Roman No9 L with `\falt Times New Roman` for its body. Writer renders
  a monospaced title and serif body. Scope renders both in a proportional sans-serif face.
  The font-table reader skips the saved alternate name.
  [Gpg4win RTF license](https://github.com/gpg/gpg4win/blob/d0c7cde0f9862ff865fcc31d822e763f0c761888/src/gpl.rtf).
- Next: retain bounded alternate names and family hints. Resolve the authored primary face
  first, then use the declared alternate or a compatible family when the primary is unavailable.
- Done when: the license keeps its monospaced title and serif body on a host without the exact
  primary names, with its saved font sizes and run boundaries preserved.
- Related: app.scope.rtf.002
