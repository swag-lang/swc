# Swag Scope ODS Viewer Backlog

Reading and inspecting OpenDocument spreadsheets.

### app.scope.ods.001 — Preserve Calc number style and geometry beyond the covered subset

- Evidence: saved display strings win, and the number-style fixture already reconstructs common
  missing display strings. Unsupported styles retain raw values with a limitation notice.
  Repeated ranges stay sparse, and inherited rows, columns and merges survive. The ODS adapter
  retains the active sheet and grid visibility but omits more detailed per-sheet view settings.
  [LibreOffice Calc Guide](https://books.libreoffice.org/en/CG75/CG75-CalcGuide.pdf).
- Next: isolate a locale-dependent format, condition-dependent style and missing cached label;
  then bind saved freeze/split and viewport settings to the shared workbook view.
- Done when: supported number formats and viewport settings agree with the producer, raw
  stored values and logical addresses stay reachable, and unhandled styles are named.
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

- Evidence: the workbook scanner skips annotations, frame objects and shapes. Its fixture checks
  that annotation contents stay out of the stored cell display value. Scope shows Sheet1’s
  month data and sums but omits both charts anchored at row 23, without a chart-specific notice.
  Calc renders both line charts below the same data. [QGIS download statistics](https://github.com/qgis/QGIS/blob/12b5a43ac32e71cb4f34a543da7097d489d87f4d/doc/qgis-download-stats.ods).
- Next: resolve the QGIS chart frames to A23 and F23 and display their stored replacements
  where supported. Retain annotation bodies and authors separately from cell values.
- Done when: annotations can be opened from their cells or explicitly included in search, style
  and view transforms place supported drawings and charts, and omissions do not alter cell text.
- Related: app.scope.odg.001, app.scope.xlsx.008, app.scope.viewers.009
