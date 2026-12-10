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
  font matching and comments remain absent. [Excel's frozen panes](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns)
  illustrate why authored grid navigation matters to reading.
  Calc renders the column chart in `viewer.monthly-budget.xlsx`. Swag Scope supports
  worksheet-referenced line charts, but the budget chart area remains blank. The budget chart
  uses `barChart` with `barDir="col"` and stores the Income and Expenses points as 3750 and 2336.
  [File Viewer Plus 7](https://fileviewerplus.com/support/spreadsheet_files) documents charts,
  graphics, cell formatting and print preview. It also reads XLS, XLSM and workbook templates.
- Next: use the monthly budget fixture to preserve the saved column chart and display its
  bounded series from referenced worksheet values. Extend inherited blank-cell paint,
  named font matching, rectangular selection and sheet-qualified addresses with producer fixtures.
  Cover conditional number formats, fractions, scientific notation and localized dates. Keep
  unsupported codes explicit.
- Done when: real workbooks show their authored grid and formatted values, frozen and hidden regions
  behave as declared, supported charts show their stored data, formulas stay inert, large sheets
  stay bounded, and every omitted construct is explicitly reported.
- Related: app.scope.table.001, app.scope.table.003, app.scope.viewers.009

### app.scope.xlsx.007 — Render conditional data bars and honor hidden values

- Next: read the data-bar rule and its extension for the budget worksheet, including the saved
  maximum, color, and `showValue` flag. Resolve locally stored values without running formulas.
- Done when: `viewer.monthly-budget.xlsx` shows the data bar at `E4:G5` and the stored number is
  hidden as requested. Ordinary cell text and static fills outside the rule remain intact.
- Evidence: the workbook declares a `dataBar` at `E4` with `showValue="0"` and an extended
  solid-color rule. Calc shows the green bar over the blue fill. Swag Scope shows the blue fill
  and the raw cell display `2336`.

### app.scope.xlsx.008 — Read filters declared by embedded Excel tables

- Next: resolve worksheet `tablePart` relationships and feed each table's `autoFilter` range
  into the existing XLSX filter controls.
- Done when: the income and expenses tables expose their own header filters and applying or
  clearing a criterion preserves the other table's view on the same worksheet.
- Evidence: in `viewer.monthly-budget.xlsx`, the table parts declare filters at `B4:C7` and
  `B10:C23`. Calc shows drop-downs on both header rows. Swag Scope shows the labels without
  the controls.
