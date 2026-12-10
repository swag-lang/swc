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
  font matching, comments and charts remain absent. [Excel's frozen panes](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns)
  illustrate why authored grid navigation matters to reading.
  An XLSX derived from the UN World Population Prospects 2024 estimates contains a 74-point
  Belize population line chart anchored at `F2`. Calc renders the title, axes and series while
  Swag Scope leaves the drawing area blank.
  [File Viewer Plus 7](https://fileviewerplus.com/support/spreadsheet_files) documents charts,
  graphics, cell formatting and print preview. It also reads XLS, XLSM and workbook templates.
- Next: use the Belize line chart to resolve worksheet drawing relationships, preserve its anchor
  and display a bounded series from the referenced worksheet values. Extend inherited blank-cell paint,
  named font matching, rectangular selection and sheet-qualified addresses with producer fixtures.
  Cover conditional number formats, fractions, scientific notation and localized dates. Keep
  unsupported codes explicit.
- Done when: real workbooks show their authored grid and formatted values, frozen and hidden regions
  behave as declared, supported charts show their stored data, formulas stay inert, large sheets
  stay bounded, and every omitted construct is explicitly reported.
- Related: app.scope.table.001, app.scope.table.003, app.scope.viewers.009

### app.scope.xlsx.004 — Render General numbers without binary rounding noise

- Next: use a precision-aware General display formatter and keep numeric comparison tied to the
  stored number.
- Done when: General values display without floating-point tails and adapt to the available cell
  width, while numeric filters still use stored values.
- Evidence: in the UN World Population Prospects 2024 Belize population excerpt, `Estimates!D5`
  is General with XML value `74.43600000000001`. Swag Scope shows that decimal tail while Calc
  shows `74.436`. At `D8`, Swag Scope shows `80.95699999999999` and Calc shows `80.957`.

### app.scope.xlsx.005 — Derive authored column widths from Normal-style font metrics

- Next: use the Normal font's maximum digit width when converting XLSX column widths, with the
  resolved font fallback when the workbook font is unavailable.
- Done when: column widths and wrapped line breaks on the UN workbook's `NOTES` sheet stay
  consistent with the stored width and the resolved Normal font at the same scale.
- Evidence: `NOTES!A` declares width `116.83203125` and Normal uses Calibri 8 pt. On the same
  desktop, the solid header spans 823 pixels in Swag Scope and 685 pixels in Calc at 100%.
  Wrapped notes break differently. Swag Scope uses a fixed seven-pixel digit width.
- Related: app.scope.xlsx.001

### app.scope.xlsx.006 — Show and edit saved multi-value filter selections

- Next: enumerate distinct column values and preselect the items from the saved criterion.
- Done when: reopening a multi-value filter identifies all selected values and lets readers
  change the selection without rewriting the XLSX or dropping other filter conditions.
- Evidence: in the UN estimates excerpt with a saved country filter, both viewers restore the
  Costa Rica and Panama rows. Calc presents both items checked and the unselected countries
  available. Swag Scope presents an empty single-value field.
