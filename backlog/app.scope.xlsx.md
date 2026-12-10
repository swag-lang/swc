# Swag Scope XLSX Viewer Backlog

Reading and inspecting Excel workbooks in XLSX format.

### app.scope.xlsx.001 — Complete XLSX grid and chart fidelity

- Evidence: at 100%, a stored width of 28 with Calibri measures about 196 px in Scope and
  228 px in Calc. At 11 pt, Liberation Sans gives about 224/221 px and DejaVu Sans about
  280/253 px. Compare the Normal font metrics and substitutions against Excel or another OOXML
  reference before changing the conversion.
- Next: check more workbook locales and add stacked upright cell text. Compare automatic chart
  bounds, remaining Cartesian legend positions and overlays, and value axes without series values.
- Done when: fixtures establish the locale and width conversions, cover upright text and the
  remaining chart cases, and name unsupported constructs without evaluating formulas or
  sacrificing bounded sheet rendering.
- Related: app.scope.table.001, app.scope.table.003, app.scope.viewers.009

### app.scope.xlsx.002 — Extend XLSX conditional formatting coverage

- Evidence: [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
  has 42 rules over 18 sheets. Products1 and Products3 can exercise relative date rules by
  changing stored cell values. Month periods are supported; other periods and formula forms remain.
- Next: check the remaining date periods and conditional rules in producer workbooks. Use bounded
  evaluation over cached values and keep arbitrary worksheet formulas inert.
- Done when: each added rule has a focused fixture and the viewer reports omitted rules.

### app.scope.xlsx.003 — Extend pivot styles, filters, and summary functions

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

- Evidence: BookTour repeats its data and totals column DXFs in cell XFs, so those cells cannot
  establish table-style precedence. `tableStyle.xlsx` stores distinct totals DXFs across `B2:E7`.
- Next: test a workbook where the table definition is the sole source of per-column formatting.
  Apply the table DXFs with the correct precedence against direct cell formatting.
- Done when: table-only data and totals formatting is visible in the fixture, and omitted
  effects are reported.

### app.scope.xlsx.005 — Inspect remaining worksheet validation rules and prompts

- Evidence: `Products2!G9` in [BookTour.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/BookTour.xlsx)
  has a formula-dependent list. Scope displays the saved value and reports the unavailable list.
- Next: check saved input prompts and validation rules beyond the supported literal and range
  lists. Determine which formula-backed lists can be inspected without evaluating formulas.
- Done when: fixtures cover the supported prompts and rule details, and unavailable choices are
  identified while the saved cell value remains readable.

### app.scope.xlsx.008 — Complete worksheet shape transforms and effects

- Next: compare grouped and flipped drawing transforms against Calc, then check the remaining
  effects, label alignment, and external-link behavior on [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
  and fixtures that isolate those features.
- Done when: supported shapes preserve their authored transforms, effects, and labels, and
  external-link handling follows the viewer's link policy.

### app.scope.xlsx.010 — Match automatic scatter bounds and smooth curves

- Evidence: the automatic horizontal axis in [SimpleScatterChart.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/SimpleScatterChart.xlsx)
  ends at 1 in Scope and 1.2 in Calc; the bottom legend and automatic title already agree.
- Next: compare the bounds with a reference reader and add a saved scatter series with smoothing.
- Done when: fixtures cover automatic XY bounds and smooth curves while authored bounds stay fixed.
- Related: app.scope.xlsx.001

### app.scope.xlsx.012 — Preserve pie and doughnut label placement

- Next: compare individual label positions and legend typography on `WithThreeCharts.xlsx` and
  a labelled multi-ring doughnut fixture. Coordinate depth and wall effects with app.scope.xlsx.018.
- Done when: fixture labels and legends follow their authored placement and typography, with
  omitted effects reported.
- Related: app.scope.xlsx.018

### app.scope.xlsx.015 — Check automatic line-chart axes and smoothing

- Next: compare automatic axes and authored smooth line segments with Calc. Use
  [123233_charts.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/123233_charts.xlsx)
  and fixtures that distinguish default axes from explicit bounds and smoothed segments from lines.
- Done when: tests cover the chosen automatic scaling and smoothing while series styles and
  authored axis titles remain intact.

### app.scope.xlsx.016 — Check sparkline date axes and filtered rows

- Next: compare date-axis spacing and recalculation after sheet filters, starting with the
  sparklines on Basic features in [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx).
  Verify the red indexed low marker against the workbook specification before copying Calc's black.
- Done when: fixtures demonstrate date spacing and filtered-row behavior and preserve authored
  marker roles.

### app.scope.xlsx.018 — Finish three-dimensional pie walls and effects

- Next: add a fixture with exploded slices to test the exposed side faces. Compare sizing and
  title metrics on Basic features in [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx)
  and identify which other three-dimensional chart forms warrant support.
- Done when: exploded slice walls follow the authored camera and depth, chart and title sizes
  are accounted for, and unsupported three-dimensional chart effects are reported.

### app.scope.xlsx.019 — Match three-dimensional ribbon perspective and axes

- Evidence: Basic features in [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx)
  still differs from Calc in perspective, automatic scaling, and gridlines.
- Next: isolate those differences in a fixture with readable values and saved camera settings.
- Done when: the fixture verifies the authored gridlines, perspective, and automatic scale.

### app.scope.xlsx.021 — Expand worksheet equation layout

- Next: add fixtures for inline equations and OOXML math structures beyond text, fractions, and
  paired scripts. The standalone equation in Basic features remains a regression reference.
- Done when: supported structures preserve math layout and inline placement, and unsupported
  math is identified at the drawing.
