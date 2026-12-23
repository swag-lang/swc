# Swag Scope ODS Viewer Backlog

Reading and inspecting OpenDocument spreadsheets.

Reference product: [LibreOffice Calc Guide](https://books.libreoffice.org/en/CG75/CG75-CalcGuide.pdf). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.ods.001 — Preserve Calc number style and geometry beyond the covered subset

- Evidence: saved display strings win; when they are absent the number, percentage, currency,
  date, time and conditional styles are translated to the XLSX format engine and match Calc 24.2
  on a 49-row generated workbook except where Scope follows Excel (`-0.004` as `0.00` keeps its
  sign; `?/??` fractions are not space padded). Fill characters and reserved widths in accounting
  styles, eras, quarters, week numbers, embedded text and languages other than English, French,
  German, Spanish, Italian, Portuguese and Dutch with textual names still keep the raw value and
  count as omitted. Calc writes the quarter, week and era of 1 March 2026 as `T1 1er trimestre 9
  d.C.` in Spanish and `T1 1o trimestre 9 dC` in Italian: the quarter ordinal and the era
  abbreviation depend on the language and the week number on its week rule, so those styles need
  per-language tables. Repeated empty
  rows without paint stay sparse, blank cells that repeat a column or row default are painted from
  that default instead of stored, and inherited rows, columns and merges survive. The shared grid
  uses saved per-sheet cursors, including one in the blank tail below the last populated row,
  and unsplit origins within its scroll bounds. Cells without a stated size use Calc's 10 pt.
  The FY2015–2016 deficit cells C28:D28 showed `#####` with an 11 pt fallback; that workbook
  could not be re-fetched to confirm they now fit.
  [FY1999–2000 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/1999-2000/state-budget-FY1999-2000.ods) ·
  [FY1997–1998 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/1997-1998/state-budget-FY1997-1998.ods) ·
  [FY2013–2014 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/2013-2014/state-budget-FY2013-2014.ods) ·
  [FY2015–2016 budget](https://github.com/bahrainwatch/bahrain-budgets/blob/5ed3fd811b7c81b36ed5d1386e3a5c2bbb6989ac/2015-2016/state-budget-FY2015-2016.ods).
  [LibreOffice Calc Guide](https://books.libreoffice.org/en/CG75/CG75-CalcGuide.pdf).
- Evidence: the 86,782-byte contribution organizer opens in Calc on TITULAR at E15. Scope
  rejected the workbook as too large. TITULAR stores just 21 row elements, including a run of
  1,048,551 empty rows from row 25. Column A inherits its black fill from the column’s default
  cell style. A synthetic workbook with the same structure now loads without a stored cell per
  blank row, but the published file itself has not been reopened. INFORMES and NOTAS have the
  same inherited fill on their own blank runs.
  [Published contribution organizer](https://github.com/getupmarca-wq/contribution-tracking-spreadsheet/blob/6ae6fe4d48c884328764f051c1b23905e793e2f1/planlha%20de%20contribi%C3%A7%C3%A3o.ods).
- Next: isolate locale-dependent number formats and condition-dependent styles beyond the
  translated subset, and add accounting fill and reserved-width styles. Retain a message-form
  cell's paragraph spacing at its saved row height. Free splits are read (the `Free` sheet of
  `ods/frozen-panes.ods`: bars at 300 and 200 pixels, one origin per pane) and the shared grid
  paints four panes, scrolls the one under the pointer and keeps the keys in the active pane.
  The cursor and the validation button hang on the active pane only, while the filter button,
  note marker, validation button and shape link are hit where the pane under the pointer draws
  them. A free split may sit beside a frozen split on the other axis (`ods/mixed-splits.ods`;
  Calc's UNO API cannot produce that mix, so its settings were patched by hand, and Calc loads and
  saves them again), and an XLSX `state="split"` pane reads as a free split
  (`xlsx/split-panes.xlsx`): its twips divide by 15 into pixels, the sheet view's top left cell
  starts the panes before a bar and the pane's own cell the bottom-right one. Calc scales the same
  twips by about 0.97 horizontally, and whether Excel measures a bar from the header edge or the
  first cell was not captured. The bars are drawn as 2 px rules; Calc's own bar was not captured
  because a PDF export has no view, nor was whether Calc paints a selected range in every pane
  (Scope does). Saved zoom
  (`ZoomValue` with `ZoomType` 0, and the XLSX `zoomScale` of the normal view) scales column
  widths, row heights, cell fonts and drawing frames by the same factor, which the keyboard, the
  wheel and `scope.xlsx.setZoom` change. The row and column headers, their font, the cell
  padding, shape text, the cartesian, bar and scatter chart margins, ticks and legend swatches scale
  with it too; the pie and ribbon chart painters and the chart title rules still use fixed
  margins, and whether Calc itself scales its headers was not captured (a PDF export has no
  headers). Calc's optimal and page-fit zoom types stay at 100 percent. Confirm the FY2015–2016 deficit cells and the contribution organizer on
  their published files.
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
  legends and callouts. Scope keeps each cell annotation's author and paragraphs as a worksheet note beside the cell
  address, outside its displayed value. A click on the note marker opens it and search matches the
  note text, but the saved annotation date is not read. Pictures, text boxes, rectangles, ellipses,
  lines with arrow heads, polygons, the common polygonal custom shapes and groups are drawn at their
  cell or sheet anchor (`ods/drawings.ods`). Callouts lose their pointer, elbow connectors are drawn
  straight, freehand paths, polylines and other custom shapes keep only their text, dashes and
  gradient, hatch and bitmap fills are flat, and SVM previews and form controls are skipped.
  Clustered, stacked, percentage and horizontal `chart:bar` objects, a `chart:line` series among
  the bars, a series on `secondary-y` with its own number style and title, axis number styles,
  value data labels with their saved position and a legend above or below the plot now share the
  XLSX projection and agree with Calc 24.2 on the generated chart-combos fixture. A frame with
  `table:end-cell-address` follows its end cell and offsets as Calc does. The Employee Attrition
  Analysis dashboard keeps both column charts (four and three categories, the Yes gap under
  Unknown) but was only inspected by model, not by pixels, because the published file is not a
  fixture. Subtitles, hand-placed legends (equal shares of the saved box), `chart:interpolation`
  cubic splines and the number style of data labels now follow `ods/chart-styles.ods`, and an
  automatic axis keeps Calc's margin of 5 percent of the data span (a stacked total of 3,350 ends
  at 4,000, an exact major unit adds one more); that rule is fitted to the combos chart and to
  the two scatter axes of `SimpleScatterChart.xlsx`, and applies to ODS charts only. Line points
  sit at the category centers when the axis saves `loext:major-origin` 0.5, splines are Calc's
  natural cubic spline (sampled 20 steps per segment, matched to its PDF paths within 0.05 pt),
  the plot top sits below a subtitle, `chart:scatter` charts with one shared `chart:domain` are
  read (`ods/scatter-charts.ods`), sheet-level `table:shapes` frames anchor absolutely, and the
  lines and text frames saved after the plot area are floating callouts painted over the chart
  without moving the plot (`ods/chart-callouts.ods`; Calc's shadow, the paragraph padding and
  the arrow size are not read). The title and subtitle positions are approximations of Calc's
  automatic layout, Scope omits the gray plot wall and chooses its own value tick step (1 where
  Calc picks 2). Pie, ring and area charts follow Calc's direction, start angle, ring order, point
  colors and percentage labels. Net, stock, bubble and 3D charts are still omitted.
  [QGIS download statistics](https://github.com/qgis/QGIS/blob/12b5a43ac32e71cb4f34a543da7097d489d87f4d/doc/qgis-download-stats.ods)
  [Employee Attrition Analysis](https://github.com/shark090604/Employee-Attrition-Analysis/blob/4f65584ffd0a5222c1f2e57fb206837597180e58/Employee_Attrition_Analysis.ods).
- Next: preserve marker direction, the plot layout (`chart:coordinate-region`), scatter series
  with their own domains, the callout shadow and padding, and Calc's x labels at the axis
  crossing. Check previews for unsupported types.
- Done when: annotation dates and Calc's own note markers match, style
  and view transforms place supported drawings and charts, and omissions do not alter cell text.
- Related: app.scope.odg.001, app.scope.xlsx.008, app.scope.viewers.009

### app.scope.ods.004 — Open the selected Calc sheet without projecting the full workbook

- Evidence: ODS loads and validates the whole `content.xml` part, reads styles and then projects
  the workbook before the shared sheet viewer opens.
- Next: index sheet and style ranges with bounded reads, then load the active grid and its
  referenced assets without materializing other sheets.
- Done when: adding large unrelated sheets leaves first-grid projection and memory bounded,
  and sheet switching, search, printing and cancellation keep the same workbook revision.
- Related: app.scope.xlsx.029, app.scope.viewers.004, app.scope.viewers.009

### app.scope.ods.005 — Read Calc conditional formats, validation lists and sparklines

- Evidence: the shared grid paints conditional formats, data bars, icon sets, sparklines and validation
  lists for XLSX, but the ODS reader parses none of their definitions. A cell style that carries a
  `style:map` only marks the sheet as simplified, and validation rules and sparklines leave no
  notice.
- Next: save the rules of `xlsx/rules-gallery.xlsx` and the sparklines of
  `xlsx/sparklines-tables.xlsx` as ODS from Calc, then map `calcext:conditional-formats`,
  `calcext:sparkline-groups` and `table:content-validations` onto the shared sheet model.
- Done when: those ODS copies show the same rules, sparklines and list choices as the XLSX originals
  from saved values, and unsupported rules are named.
- Related: app.scope.xlsx.002, app.scope.xlsx.005, app.scope.xlsx.016
