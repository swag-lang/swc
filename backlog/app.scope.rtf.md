# Swag Scope RTF Viewer Backlog

Reading and inspecting Rich Text Format documents.

### app.scope.rtf.001 — Decode RTF code pages and font-local encodings

- Evidence: `Rtf.Reader` rejects an explicit `ansicpg` other than 1252 and uses Windows-1252 for
  byte/hex text. It already parses `\u` and `\uc` fallback. [LibreOffice Writer's RTF reader](https://github.com/LibreOffice/core/blob/master/sw/source/writerfilter/rtftok/rtfdocumentimpl.cxx)
  provides a reference implementation for encoding and font charset handling.
- Next: compare Cyrillic and East Asian RTF and mixed-font escapes from independent producers;
  route default and font-local bytes through a bounded decoder without consuming Unicode fallback
  bytes twice.
- Done when: declared code pages and charset switches preserve supported text, multibyte and
  Unicode fallback cases have regression fixtures, and unavailable pages are named.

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

### app.scope.rtf.004 — Preserve escaped line endings in Cocoa RTF

- Evidence: the Cocoa-generated MacVim credits contain 35 escaped physical line endings and no
  `\par` words. Writer preserves their short lines and blank separators. Scope joins the entire
  document into one paragraph. [MacVim application credits](https://github.com/macvim-dev/macvim/blob/7b9155244998bd0361f0ac63b23f88d06c9c2562/src/MacVim/Credits.rtf).
- Next: distinguish backslash followed by a physical line ending from ordinary source whitespace.
  Preserve the intended paragraph break for LF and CRLF forms while honoring destination skips.
- Done when: the credits headings, names and paragraph spacing stay distinct, and plain source
  newlines with no escape still act as lexical whitespace.
- Related: app.scope.rtf.002

### app.scope.rtf.005 — Read RTF files with a terminal NUL after the root group

- Evidence: Scope rejects the shipped VLC installer license as damaged. Writer renders seven
  pages. The original ends in CRLF and a single NUL after the closing root brace, which the
  reader rejects in its trailing-whitespace check. [VLC installer license](https://github.com/videolan/vlc/blob/e398e863db98ff5ea867fda3e2ed02a5bd11e918/extras/package/win32/msi/LICENSE.rtf).
- Next: accept the observed single terminal NUL after a balanced root group and trailing
  whitespace. Test unmatched groups and additional bytes after the terminator independently.
- Done when: the source license opens with its heading and paragraphs, and malformed suffixes
  and unbalanced roots retain their explicit failure.
