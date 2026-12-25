# Swag Scope RTF Viewer Backlog

Reading and inspecting Rich Text Format documents.

Reference product: [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.rtf.003 — Lay out RTF columns, frames and drawn shapes

- Tags: #feature #refactor #conformance #rendering #office
- Evidence: sheets, running texts, notes, comments, fields, tracked changes and table geometry
  follow the document. A section in several columns reads as one and says so. The paragraphs of a
  positioned frame (`\posx`, `\absw`) and the words of a text box stay in reading order instead of
  taking their place on the sheet, and a drawn shape without a picture or words is counted as not
  shown.
- Next: compare a two-column newsletter with a positioned frame and a filled shape in Writer, then
  share the column and anchor layout of the Word reader.
- Done when: supported columns, frames and shapes take their authored place, and the others keep a
  local notice.
- Related: app.scope.docx.001, app.scope.docx.004, app.scope.viewers.002
