# Swag Scope XLSX Viewer Backlog

Reading and inspecting Excel workbooks in XLSX format.

### app.scope.xlsx.001 — XLSX reading omits saved grid and chart details

- Evidence: the XLSX reader orders sheets and shows values or uncached formula expressions in a
  512-column grid. One sheet is shown at a time, starting with the saved active sheet; the
  filterable outline, arrows and Ctrl+Page Up/Down switch sheets. Hidden and very-hidden sheets
  stay hidden until explicitly revealed. The native grid preserves declared column widths, row
  heights, sparse addresses, disjoint merged cells and hidden rows/columns; a separate command
  reveals hidden ranges. Cell selection, keyboard moves, copy and a theme-aware text view support
  reading, and `:` with a cell address in the lens selects that cell. Only visible rows are
  painted, including million-row address spans. Authored frozen row and column panes now remain
  pinned above and beside the scrolling body. Direct and base
  XFs now retain font size/emphasis, colors, solid fills, common borders, alignment, wrapping and
  Normal-font indents. Spreadsheet theme/indexed colors and luminance tints are resolved; numeric
  overflow stays explicit. Common built-in and custom currency, grouped decimal, percentage,
  date and elapsed-time formats retain both Excel date systems and the fictitious 1900 leap day.
  Unsupported formats keep the stored value and a notice; unsupported visual effects are labelled
  simplified. Saved cells now inherit custom row XFs and then column XFs when their own style
  is absent; explicit cell XF zero remains an override. Producer output and a LibreOffice re-save
  confirm this precedence. Unsaved blank regions still have no inherited paint. Exact named
  font matching remains absent. [Excel's frozen panes](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns)
  illustrate why authored grid navigation matters to reading.
  [File Viewer Plus 7](https://fileviewerplus.com/support/spreadsheet_files) documents charts,
  graphics, cell formatting and print preview. It also reads XLS, XLSM and workbook templates.
- Next: extend inherited blank-cell paint and verify the result with an XLSX producer fixture.
  Cover named font matching, rectangular selection and sheet-qualified addresses with producer
  fixtures.
  A Calc comparison verifies full weekday and month names for English, French ([$-40C])
  and German ([$-407]). Cover localized abbreviations, additional workbook locales and
  system long dates ([$-F800]). Calc displays Monday, January 1, 2024 for the latter
  with English system settings while Scope displays serial 45292. Keep unsupported codes explicit.
  Check the Normal font metrics used to convert column widths. In the locale fixture, width 28
  measures about 228 pixels in Calc and 196 pixels in Scope at 100%. The French December date
  fits in Calc and shows the overflow marker in Scope.
- Done when: real workbooks show their authored grid and formatted values, frozen and hidden regions
  behave as declared, supported charts show their stored data, formulas stay inert, large sheets
  stay bounded, and every omitted construct is explicitly reported.
- Related: app.scope.table.001, app.scope.table.003, app.scope.viewers.009
