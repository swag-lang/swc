# Swag Scope XLSX Viewer Backlog

Reading and inspecting Excel workbooks in XLSX format.

Reference product: [Excel](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.xlsx.001 — Complete XLSX grid and chart fidelity

- Tags: #bug #conformance #rendering #office
- Evidence: Scope converts a stored width to pixels with the integer digit advance Excel measures
  for the Normal font (7 px for Calibri 11, 8 px for Arial 11, Verdana 10 or Segoe UI 11). Calc
  24.2 multiplies the same stored width by the fractional digit advance of the installed face
  instead: for a stored width of 20 it gives 148 px for Calibri 11 and Arial 10 (7.4), 163 px
  for Arial 11 (8.1), 172 px for Verdana 10 (8.6), 187 px for DejaVu Sans 11 (9.3) and 189 px
  for Calibri 14 (9.5), so Calc columns are 3-6% wider than Excel's pixel grid. Scope has no
  digit table for other families and falls back to a point-size estimate.
- Evidence: D4:D6 retain their saved amounts and separate the currency symbol from the amount,
  following the leading space fill in custom format 44. Scope’s columns remain 81 px wide while
  Calc uses about 86 px. [Microsoft course workbook](https://github.com/microsoft/Data-Science-For-Beginners/blob/d3470eec12ded1616a7c662ec3825fc7818813f1/2-Working-With-Data/06-non-relational/CocaColaCo.xlsx).
- Evidence: the Info sheet’s italic B9 fits in two complete lines at its saved 37-point height
  after Scope resolves Calibri to Carlito. Scope wraps before `visualization`; Calc wraps before
  `pages`. The bitmap logo and black area remain visible in both readers.
  [Microsoft Power BI workbook, obviEnce ©](https://github.com/microsoft/powerbi-desktop-samples/blob/5b70f4219e748558394ecec59ba08c8fdd05e964/powerbi-service-samples/IT%20Spend%20Analysis%20Sample-no-PV.xlsx).
- Evidence: on 80 generated format cases, Calc 24.2 and Scope agree on displayed text except
  where Scope follows Excel: `h:mm:ss` rounds 64903.68 s up to 18:01:44 where Calc truncates to
  18:01:43, `General` keeps 1.2345E-05 where Calc writes 0.000012345, and `0` shows -0 for -0.4
  where Calc shows 0. Calc also pads `?.??` and `# ??/16` with spaces that Scope omits.
- Evidence: on a generated fixture of merged ranges, frozen panes at B3, a hidden row and
  column, stored and missing row heights and wrapped text, Calc 24.2 and Scope agree on the
  merges, the frozen rows and columns and the hidden ranges. Rows without a stored height now fit
  their wrapped or enlarged text at the font height plus two pixels per line (80 px for four
  Calibri 11 lines, 35 px for a 20 pt cell), where Calc gives 73.6 and 32.6 px. Excel is the
  authority for XLSX row fitting and wrapping because the workbook is Excel's own format; Calc
  is the authority for ODS, whose rows always carry the height Calc saved. Calc 24.2 with Carlito
  steps each added wrapped line by 12.9 px at 8 pt, 14.9 px at 10 pt, 17.9 px at 11 pt, 22.9 px at
  14 pt and 32.8 px at 20 pt, from a first line of 17.1, 17.1, 19.9, 24.9 and 34.8 px (an optimal
  height never goes below 17.1 px, Liberation Sans 10 pt and DejaVu Sans 10 pt included). Calc's
  wrapped line breaks were not compared glyph by glyph, because the fixture runs have no system
  fonts and Scope draws the Carlito and Liberation substitutes from its own test faces.
- Next: extend accounting layout to `?` placeholders beside digits, and pad `# ??/16` fractions
  as Calc does. Add digit advances for more Normal families (Cambria,
  Georgia, Trebuchet) or measure the substitute face. Verify wrapped line metrics at saved widths
  and heights. Check
  more workbook locales, stacked upright cell text and remaining chart bounds, legend positions,
  overlays and value axes.
- Done when: accounting symbols and amounts preserve their authored placement, wrapped labels fit
  at the demonstrated saved sizes, tests establish locale and width conversions, upright text and
  chart cases retain authored placement, and unsupported constructs are named without evaluating
  formulas or sacrificing bounded sheet rendering.
- Related: app.scope.table.001, app.scope.viewers.009

### app.scope.xlsx.002 — Extend XLSX conditional formatting coverage

- Tags: #feature #conformance #rendering #office
- Evidence: [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
  has 42 rules over 18 sheets. Products1 and Products3 can exercise relative date rules by
  changing stored cell values. Month periods are supported; other periods and formula forms remain.
- Evidence: on the generated `xlsx/rules-gallery.xlsx` Scope and Calc 24.2 agree on data bars, a
  three color scale, `3Arrows` icons, greater-than and between cell-is rules, top-n, text and
  duplicate rules. Calc 24.2 draws no table style, so table styles have no Calc reference.
- Next: check the remaining date periods and conditional rules in producer workbooks. Use bounded
  evaluation over cached values and keep arbitrary worksheet formulas inert.
- Done when: each added rule has a focused fixture and the viewer reports omitted rules.

### app.scope.xlsx.003 — Extend pivot styles, filters, and summary functions

- Tags: #feature #conformance #office
- Evidence: multi-member page filters are available; row and column selections still need their
  equivalent. On [ExcelPivotTableSample.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ExcelPivotTableSample.xlsx),
  empty authored columns stay visible in Scope and are removed in Calc. On a themed copy, the
  bold 3 Jan label can overflow the saved column width with a substitute face.
- Next: implement omitted style regions and multi-member row and column filters. Check other
  summary functions when exercised by a producer workbook and compare empty-column and label
  placement. Keep formulas inert and cells outside the pivot intact.
- Done when: fixtures exercise the remaining style regions and combined multi-member filters,
  and the information view identifies unsupported filtering or aggregation.

### app.scope.xlsx.004 — Apply per-column differential formats in structured tables

- Tags: #feature #conformance #rendering #office
- Evidence: values with matching direct cell and table styles cannot establish precedence. Apache
  POI's [tableStyle.xlsx](https://github.com/apache/poi/blob/trunk/test-data/spreadsheet/tableStyle.xlsx)
  stores distinct totals DXFs across `B2:E7`.
- Next: test a workbook where the table definition is the sole source of per-column formatting.
  Apply the table DXFs with the correct precedence against direct cell formatting.
- Evidence: Calc 24.2 draws no table style, so none has a Calc reference. The built-in styles follow
  Excel's documented definitions; `xlsx/sparklines-tables.xlsx` shows `TableStyleMedium2` banding and header.
- Done when: table-only data and totals formatting is visible in the fixture, and omitted
  effects are reported.

### app.scope.xlsx.005 — Inspect remaining worksheet validation rules and prompts

- Tags: #feature #ui #office
- Evidence: the validation fixtures cover saved literal and range lists and leave unsupported
  formula-dependent choice sources unavailable while preserving the saved value.
- Next: check saved input prompts and validation rules beyond the supported literal and range
  lists. Determine which formula-backed lists can be inspected without evaluating formulas.
- Done when: fixtures cover the supported prompts and rule details, and unavailable choices are
  identified while the saved cell value remains readable.

### app.scope.xlsx.008 — Complete worksheet shape transforms and effects

- Tags: #feature #conformance #rendering #office
- Evidence: outlines, connectors, nested groups, bitmap crops, flips and rotations, picture and pattern
  fills, dashes, line heads and per-paragraph labels follow the file and were compared with Calc 24.2
  on `xlsx/drawings/pictures-and-strokes.xlsx`. Shadows, bevels, compound, gradient and pattern
  strokes, picture recoloring, mixed sizes inside a paragraph, justified, numbered and stacked text
  are left out and reported as simplified. EMF and WMF pictures are drawn (`metafile/metafiles.xlsx`);
  ink without a fallback is counted as not shown.
- Next: draw outer shadows and mixed run sizes, then check external-link behavior
  on [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
  and fixtures that isolate those features.
- Done when: supported shapes preserve their authored transforms, effects, and labels, and
  external-link handling follows the viewer's link policy.

### app.scope.xlsx.010 — Match automatic scatter bounds

- Tags: #bug #validate #conformance #rendering #office
- Evidence: the automatic horizontal axis in [SimpleScatterChart.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/SimpleScatterChart.xlsx)
  ends at 1 in Scope and 1.2 in Calc (and 7 against 6 on its other data); the bottom legend and
  automatic title already agree. Calc leaves a margin of 5 percent of the data span beyond an
  automatic end, which Scope applies to ODS charts only (`WorksheetChart.calcScale`). Microsoft's
  published rule for Excel's automatic maximum (data maximum plus 5 percent of the span, rounded
  up to a major unit) reads the same, which would make 4,000 and 1.2 right for XLSX too; no
  Excel render was available to confirm it, so XLSX axes keep the exact-unit ends.
- Next: confirm Excel's automatic bounds on a workbook rendered by Excel, then enable the margin
  for XLSX charts.
- Done when: fixtures cover automatic XY bounds while authored bounds stay fixed.
- Related: app.scope.xlsx.001

### app.scope.xlsx.012 — Preserve pie and doughnut label placement

- Tags: #bug #conformance #rendering #office
- Evidence: Emerson's “Complaints over the Weekend” pie chart stores centered 59% and 41%
  labels. Scope places them at the radial midpoint of each slice. Label ink and backgrounds and the
  chart's radial fill are drawn; label patterns are averaged to one color, and label size and bold
  are not read, without a notice.
  [Published Emerson workbook](https://github.com/microsoft/Data-Science-For-Beginners/blob/d3470eec12ded1616a7c662ec3825fc7818813f1/4-Data-Science-Lifecycle/16-communication/data-communication-emerson-presentation-graphic.xlsx).
- Next: compare per-point and outside label positions, backgrounds and legend typography on
  [WithThreeCharts.xlsx](https://github.com/apache/poi/blob/trunk/test-data/spreadsheet/WithThreeCharts.xlsx)
  and a labelled multi-ring doughnut fixture. Coordinate depth and wall effects with app.scope.xlsx.018.
- Done when: fixture labels and legends follow their authored placement and typography, with
  omitted effects reported.
- Related: app.scope.xlsx.018

### app.scope.xlsx.015 — Check automatic line-chart axes

- Tags: #validate #conformance #rendering #office
- Evidence: line points sit between the ticks or on them as `crossBetween` states. On 123233_charts.xlsx
  Calc uses a finer automatic major unit (200 million against 500 million).
- Next: compare automatic axes with Calc. Use
  [123233_charts.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/123233_charts.xlsx)
  as a baseline for line-chart grouping, then contrast explicit bounds in focused fixtures.
- Done when: tests cover the chosen automatic scaling while series styles and authored axis titles
  remain intact.

### app.scope.xlsx.016 — Check sparkline date axes and filtered rows

- Tags: #validate #conformance #rendering #office
- Next: compare date-axis spacing and recalculation after sheet filters, starting with the
  sparklines on Basic features in [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx).
  Verify the red indexed low marker against the workbook specification before copying Calc's black.
  Line, column and win-loss sparklines with first, last, high, low, negative and marker roles already
  match Calc on `xlsx/sparklines-tables.xlsx` where Calc draws them (its PDF export keeps only the
  line markers); the line stroke has no Calc reference.
- Done when: fixtures demonstrate date spacing and filtered-row behavior and preserve authored
  marker roles.

### app.scope.xlsx.018 — Finish three-dimensional pie walls and effects

- Tags: #feature #conformance #rendering #office
- Next: add a fixture with exploded slices to test the exposed side faces. Compare sizing and
  title metrics on Basic features in [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx)
  and identify which other three-dimensional chart forms warrant support.
- Done when: exploded slice walls follow the authored camera and depth, chart and title sizes
  are accounted for, and unsupported three-dimensional chart effects are reported.

### app.scope.xlsx.019 — Match three-dimensional ribbon perspective and axes

- Tags: #bug #conformance #rendering #office
- Evidence: Basic features in [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx)
  still differs from Calc in perspective, automatic scaling, and gridlines.
- Next: isolate those differences in a fixture with readable values and saved camera settings.
- Done when: the fixture verifies the authored gridlines, perspective, and automatic scale.

### app.scope.xlsx.021 — Expand worksheet equation layout

- Tags: #feature #conformance #rendering #office
- Next: add fixtures for inline equations and OOXML math structures beyond text, fractions, and
  paired scripts. The standalone equation in Basic features remains a regression reference.
- Done when: supported structures preserve math layout and inline placement, and unsupported
  math is identified at the drawing.

### app.scope.xlsx.026 — Browse defined names and inspect complex targets

- Tags: #feature #ui #office
- Evidence: the Lens now navigates visible absolute cell and rectangle targets by scoped name.
  Scope and Gnumeric select `Schedule!D5` and `Schedule!H5` for `loanAmt` and `rate` in the same
  [Loan Amortization Schedule](https://github.com/worleyek/loan-amortization/blob/5aba2760a40fdeb2ba4653d5aa8c0b9f83711aaa/loan_amortization_schedule.xlsx).
  The workbook also contains the global scalar `roundOpt`, which currently has no inspection view.
- Next: expose a filterable workbook and worksheet catalogue with the authored target and scope.
  Identify relative references, multi-area ranges, constants, formulas and external targets.
- Done when: users can distinguish identically named entries by scope, inspect each area of a
  multi-area target, and read non-navigable targets without evaluating or opening them.
- Related: app.scope.ods.002

### app.scope.xlsx.027 — Search workbook formulas and follow their references

- Tags: #feature #ui #office
- Evidence: the Lens can inspect and copy the selected cell’s stored formula and distinguish a
  saved result, empty result and missing cache. In the original
  [EMI Loan Calculator](https://github.com/roopan-99/EMI-LOAN-Calulation-with-Amortization-Schedule/tree/e5e684247f27b9b6b55f38f81a5bf3df5a386d00),
  Scope and Gnumeric expose the formula behind `Inputs!B12`. Gnumeric also reconstructs
  `Amortization Schedule!E5` as `MIN(C5-D5,B5)`. Scope shows the saved `3.07` and reports that
  this cell has no stored formula source. Cell search still examines displayed text.
- Next: index formula source separately, reconstruct supported shared formulas, and parse
  direct cell and range references for navigation.
- Done when: shared and relative references resolve for the selected cell, formula matches
  identify their sheet and address, and navigation neither evaluates formulas nor opens linked workbooks.
- Related: app.scope.xlsx.026

### app.scope.xlsx.028 — Expand worksheet print ranges and page settings

- Tags: #feature #conformance #office
- Evidence: the active worksheet previews and exports one saved rectangular area, a saved title block
  of up to 39 rows when it fits, and saved orientation and edge margins on A4, Letter and Legal paper.
  The grid uses uniform cells and falls back to default margins when an authored pair leaves no room
  for a cell. Disjoint areas, column titles, header and footer content, and saved scaling or breaks
  still lack worksheet pagination support.
- Next: support disjoint areas, repeated columns, header and footer content, saved scaling and breaks.
  Allow the current cell selection as an explicit print scope.
- Done when: a saved or selected range can preview across multiple pages with repeated headers,
  authored settings and effective scope shown, and unsupported settings are explained.
- Related: app.scope.xlsx.026, app.scope.viewers.002

### app.scope.xlsx.029 — Stream cross-sheet ranges and reuse shared workbook metadata

- Tags: #optim #memory #office
- Evidence: a deferred open projects the ranges needed by the active sheet's charts, sparklines
  and validation lists. Only the requested cells enter the temporary source model, up to 512 ranges,
  16,384 cells and 8 MiB of projected cells. The source worksheet stays deferred and chart caches
  supply saved values when its cells are unavailable. The package reader still validates and
  inflates each referenced part in full, capped at 64 MiB per part and 128 MiB combined packed and
  expanded bytes per open. Each deferred load still rereads the shared strings and styles.
- Next: reuse the immutable workbook index, styles and shared strings across loads of the same
  revision. Stream and validate referenced ZIP/XML parts so a small range can be read even when the
  full XML member exceeds the current byte limit.
- Done when: a small referenced range can be bound under a fixed working-memory budget regardless
  of full member size, and independent heavy worksheets stay outside the load.
- Related: app.scope.viewers.004, app.scope.viewers.009

### app.scope.xlsx.030 — Finish combined chart groups and verify them on the published dashboard

- Tags: #feature #validate #conformance #rendering #office
- Evidence: a column group with a line group on the same or on a secondary value axis, stacked and
  percent-stacked columns, horizontal bars, data labels at saved positions and a legend above or
  below the plot agree with Calc 24.2 on the generated `xlsx/chart-combos.xlsx`. Scope still
  skips every other group beyond the first (an area, scatter, pie or other group, or a line
  group over horizontal bars) but now names those families in the chart's top left corner
  (`xlsx/chart-groups.xlsx`); a column group on the secondary axis clusters, and stacks, on its
  own as in Calc, while a second group over horizontal bars or with another bar direction is
  still named as not drawn. Calc extends a 3,350 stacked maximum to
  $4,000 where Scope and Excel stop at $3,500. A left or top legend, `c:smooth` on line and scatter series
  (an Excel Bezier curve, where Calc draws a cubic spline that overshoots more) and series-level
  or group-level data-label formats agree with Calc on the generated `xlsx/chart-legends.xlsx`;
  a manually placed legend (`c:layout`) is not read. The Sales US dashboard's chart at H3:R13
  uses its cached January–December categories with twelve Sales bars and twelve Profit markers.
  Calc refreshes the pivot on open, sorting the months alphabetically and including a grand total.
  [Published Sales US workbook](https://github.com/ihablallo/Sales-US.Xlsx/blob/f253396373633d33ddc0939a719fce4702efeb70/Sales%20US.xlsx).
- Next: draw the area and scatter groups behind a column group and verify a legend with a saved
  manual layout against a reference workbook.
- Done when: the additional groups and manual legend preserve their saved placement, and every
  group Scope cannot draw is named beside the chart.
- Related: app.scope.xlsx.001, app.scope.xlsx.015
