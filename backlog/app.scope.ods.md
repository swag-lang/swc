# Swag Scope ODS Viewer Backlog

Reading and inspecting OpenDocument spreadsheets.

### app.scope.ods.001 — Preserve Calc number style and geometry beyond the covered subset

- Evidence: saved display strings win, and the number-style fixture already reconstructs common
  missing display strings. Unsupported styles retain raw values with a limitation notice.
  Repeated empty rows without paint stay sparse, and inherited rows, columns and merges survive.
  The shared grid uses saved per-sheet cursors and unsplit origins within its scroll bounds.
  On Bahrain's
  FY1999–2000 budget, General Expenditure now opens with D248 active and row 1 still at the top,
  as in Calc. In FY1997–1998 Revenue, Calc starts at row 21 with D33 in the blank tail after the
  last populated row. Resolving inherited Liberation Sans makes the FY2013–2014 and FY2015–2016
  summary subtotals fit at their saved widths. The FY2015–2016 deficit cells C28:D28 still show
  `#####` in Scope while Calc displays the parenthesized amounts. Calc reports 10 pt for C28,
  whose inherited style has no explicit Western font size.
  [FY1999–2000 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/1999-2000/state-budget-FY1999-2000.ods) ·
  [FY1997–1998 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/1997-1998/state-budget-FY1997-1998.ods) ·
  [FY2013–2014 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/2013-2014/state-budget-FY2013-2014.ods) ·
  [FY2015–2016 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/2015-2016/state-budget-FY2015-2016.ods).
  [LibreOffice Calc Guide](https://books.libreoffice.org/en/CG75/CG75-CalcGuide.pdf).
- Evidence: the 86,782-byte contribution organizer opens in Calc on TITULAR at E15. Scope
  rejects the workbook as too large. TITULAR stores just 21 row elements, including a run of
  1,048,551 empty rows from row 25. Column A inherits its black fill from the column’s default
  cell style. Scope charges each repeated painted blank as a materialized cell and exceeds
  its reading budget. INFORMES and NOTAS have the same inherited fill on their own blank runs.
  [Published contribution organizer](https://github.com/getupmarca-wq/contribution-tracking-spreadsheet/blob/6ae6fe4d48c884328764f051c1b23905e793e2f1/planlha%20de%20contribi%C3%A7%C3%A3o.ods).
- Evidence: on a Calc 24.2 conversion of 80 generated number formats with every cached display
  string removed, Scope keeps the raw value for most percentage, scientific, fraction, grouped,
  currency, date and duration styles (`0.00` shows 12.5, `h:mm AM/PM` shows `PT18H00M00S`).
  Real producers always save the display text, so this only matters for generated or
  stripped workbooks. The XLSX format engine in `numberformat.swg` could render the equivalent codes.
- Next: resolve font sizes for cells without an explicit size, starting with the FY2015–2016
  deficit cells, and isolate locale-dependent formats, condition-dependent styles and missing
  cached labels. Retain a message-form cell's paragraph spacing at its saved row height.
  Represent blank repeated ranges with inherited fill or borders sparsely.
  Extend the shared workbook view to saved blank-tail positions, freeze/split and zoom settings.
- Done when: supported number formats and viewport settings agree with the producer, raw stored
  values and logical addresses stay reachable, and unhandled styles are named. The contribution
  organizer opens at its saved cell, and its blank range retains its inherited fill without a
  stored cell for each row. Populated repeats remain subject to the existing resource budget.
  The IARU message form still needs its six paragraphs checked at the saved row height now that
  duplicate carriage returns no longer add blank lines.
- Related: app.scope.xlsx.001, app.scope.viewers.009

### app.scope.ods.002 — Inspect saved Calc ranges, filters and criteria

- Evidence: the reader separates visible rows from saved filtered or collapsed rows and stores
  both hidden forms together. Database ranges and filter definitions are not parsed. [Calc AutoFilter](https://help.libreoffice.org/latest/en-US/text/scalc/guide/autofilter.html)
  exposes filter columns and matched records, and [Calc range names](https://help.libreoffice.org/latest/en-US/text/scalc/guide/value_with_name.html)
  provide explicit sheet addresses.
- Next: retain named and database ranges and static stored filter criteria. Reuse shared sheet
  control commands for direct navigation and supported read-only filtering.
- Done when: saved and temporary rows/criteria can be distinguished, supported named ranges are
  reachable, and unsupported predicates show their definition without evaluating formulas.
- Related: app.scope.xlsx.026

### app.scope.ods.003 — Resolve Calc notes, drawings and embedded charts by cell

- Evidence: Scope renders both cached line charts at A23 and F23 in Sheet1, retaining four series
  per chart, saved labels and empty category slots. Scope uses the start cell and saved extent.
  Calc’s two frames are about 30 px taller at 96 dpi and include subtitles, manually placed
  legends and callouts. Scope still skips annotations, other drawing objects and the SVM preview
  parts. The ODS fixture keeps annotations out of the stored cell display value.
  On the Employee Attrition Analysis dashboard, Calc renders two clustered column charts
  anchored at A4 and F4, with eight and five visible bars respectively. Scope retains the
  three dashboard totals and omits both charts. Their `chart:bar` objects have saved local
  category and series caches. The overtime chart keeps a missing Yes value under Unknown.
  [QGIS download statistics](https://github.com/qgis/QGIS/blob/12b5a43ac32e71cb4f34a543da7097d489d87f4d/doc/qgis-download-stats.ods)
  [Employee Attrition Analysis](https://github.com/shark090604/Employee-Attrition-Analysis/blob/4f65584ffd0a5222c1f2e57fb206837597180e58/Employee_Attrition_Analysis.ods).
- Next: apply end-cell anchors and preserve authored subtitles, marker direction, callouts,
  plot layout and legend placement. Retain annotation bodies and authors separately from cell
  values. Extend the cache projection to clustered column charts and resolve their saved
  categories, series names, colors and missing values. Check previews for unsupported types.
- Done when: annotations can be opened from their cells or explicitly included in search, style
  and view transforms place supported drawings and charts, and omissions do not alter cell text.
  The two dashboard charts keep their anchors, labels, separate No and Yes series, and the gap at
  Unknown without recalculating the workbook.
- Related: app.scope.odg.001, app.scope.xlsx.008, app.scope.viewers.009
