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
  confirm this precedence. The grid paints inherited fills and borders for absent cells in its
  displayed range. [Excel's frozen panes](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns)
  illustrate why authored grid navigation matters to reading.
  [File Viewer Plus 7](https://fileviewerplus.com/support/spreadsheet_files) documents charts,
  graphics, cell formatting and print preview. It also reads XLS, XLSM and workbook templates.
- Next: cover rectangular selection and sheet-qualified addresses with producer fixtures.
  Cover additional workbook locales. Keep unsupported codes explicit.
  Check the Normal font metrics and substitute faces used to convert column widths. At 100%,
  a stored width of 28 with Calibri measures about 196 pixels in Scope and 228 in Calc.
  Repeating with explicit 11 pt Liberation Sans gives about 224 and 221 pixels respectively,
  and with 11 pt DejaVu Sans about 280 and 253 pixels. Compare against Excel or another OOXML
  reference before changing the conversion.
- Done when: real workbooks show their authored grid and formatted values, frozen and hidden regions
  behave as declared, supported charts show their stored data, formulas stay inert, large sheets
  stay bounded, and every omitted construct is explicitly reported.
- Related: app.scope.table.001, app.scope.table.003, app.scope.viewers.009


### app.scope.xlsx.002 — Render conditional icon sets and color scales

- Evidence: Apache POI's [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
  has 18 sheets and 42 rules. Calc draws traffic lights in `Regional sales!B4:B11` and
  `Regional sales2!B4:B11`. Scope displays the values without icons, including the three visible
  sales rows on the saved filtered sheet. Calc also draws two-color scales in
  `Category sales!C3:F22` and a three-color scale in `Category sales!G3:G22`, which remain
  uncolored in Scope.
- Next: read icon thresholds, color-scale stops and rule priority with the existing conditional
  formatting infrastructure. Cover the saved filter interaction and the preceding
  `stopIfTrue` rule in the same example.
- Done when: both sheets match the authored icon and gradient rules with a focused fixture and
  a comparison against Calc.

### app.scope.xlsx.003 — Expose saved pivot table controls

- Evidence: Apache POI's [LIBRE_OFFICE-116306-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-116306-0.xlsx)
  opens on `Documents Analysis`, with a saved pivot table at `A1:O31`. Scope shows the cached
  worksheet cells including the single `Row Labels` column. Calc exposes the pivot field headers
  and filter controls, and lays out the row fields in separate columns.
- Next: read the saved pivot table metadata and determine which field controls can operate on
  saved results. Preserve the cached worksheet rendering and keep workbook formulas inert.
- Done when: the reader identifies the saved pivot table and exposes supported field navigation
  with unsupported operations reported explicitly.
