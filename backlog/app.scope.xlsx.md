# Swag Scope XLSX Viewer Backlog

Reading and inspecting Excel workbooks in XLSX format.

### app.scope.xlsx.001 — XLSX reading omits saved grid and chart details

- Evidence: the XLSX reader orders sheets and shows values or uncached formula expressions in a
  grid that supports all 16,384 Excel columns. One sheet is shown at a time, starting with the saved active sheet; the
  filterable outline, arrows and Ctrl+Page Up/Down switch sheets. Hidden and very-hidden sheets
  stay hidden until explicitly revealed. The native grid preserves declared column widths, row
  heights, sparse addresses, disjoint merged cells and hidden rows/columns; a separate command
  reveals hidden ranges. Cell selection, keyboard moves, copy and a theme-aware text view support
  reading. In the lens, `:` selects a local or sheet-qualified A1 address. Only visible rows are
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
  displayed range. Saved sheet views also restore the active cell or its selection rectangle and
  the saved scrolling origin. On `xdropdown`, Scope and Calc start at `H2` with `H4` selected.
  The UN population workbook starts at `L18` on both data tabs, with its frozen panes in place.
  [dataValidationTableRange.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/dataValidationTableRange.xlsx)
  [57893-many-merges.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/57893-many-merges.xlsx)
  contains 50,000 merges. Scope now opens the original workbook and selecting C50000
  highlights the authored B50000:C50000 range, as in Calc. An interval index keeps painting
  and hit testing local to the visible cells, and overlapping declarations still fail.
  [Excel's frozen panes](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns)
  illustrate why authored grid navigation matters to reading.
  [File Viewer Plus 7](https://fileviewerplus.com/support/spreadsheet_files) documents charts,
  graphics, cell formatting and print preview. It also reads XLS, XLSM and workbook templates.
- Next: cover additional workbook locales. Keep unsupported codes explicit.
  Check the Normal font metrics and substitute faces used to convert column widths. At 100%,
  a stored width of 28 with Calibri measures about 196 pixels in Scope and 228 in Calc.
  Repeating with explicit 11 pt Liberation Sans gives about 224 and 221 pixels respectively,
  and with 11 pt DejaVu Sans about 280 and 253 pixels. Compare against Excel or another OOXML
  reference before changing the conversion.
- Done when: real workbooks show their authored grid and formatted values, frozen and hidden regions
  behave as declared, supported charts show their stored data, formulas stay inert, large sheets
  stay bounded, and every omitted construct is explicitly reported.
- Related: app.scope.table.001, app.scope.table.003, app.scope.viewers.009


### app.scope.xlsx.002 — Extend XLSX conditional formatting coverage

- Evidence: Apache POI's [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
  has 18 sheets and 42 rules. The relative-date examples in Products1 and Products3 can be
  reproduced with matching and nonmatching dates by changing only stored cell values.
  Scope recognizes month periods and bounded conjunctions. Other date periods and formula
  forms remain outside this support.
- The [Sales Plan example](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/conditional_formatting_with_formula_on_second_sheet.xlsx) now highlights A10, C10 and D10 in yellow in both readers, while B10 stays white.
  The saved rules evaluate numeric truth values and can style cells with no stored content.
  Scope also accepts parenthesized cached-cell comparisons, string operands, and bounded LEN
  and ISERROR predicates. Regression coverage distinguishes a saved error from identical literal text.
- Next: check remaining conditional rules in producer workbooks. Keep arbitrary worksheet
  formulas inert and report omitted rules.
- Done when: supported rules have focused fixtures and omitted rules are explicitly reported.

### app.scope.xlsx.003 — Expose saved pivot table controls

- Evidence: Apache POI's [LIBRE_OFFICE-116306-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-116306-0.xlsx)
  opens on `Documents Analysis`, with `PivotTable2` at `A1:O31`. Scope shows the cached worksheet
  cells including the single `Row Labels` column and lists the saved row and value fields in
  document information. Calc shows separate filterable `Implementing Agent` and `Project Status`
  row fields. The XLSX declares two row fields, 14 value fields and 8,121 cache records.
  For this compact layout, the worksheet header and lens can filter to one saved top-level group
  and restore all groups. With DPW selected, Scope and Calc retain 15 status rows and show totals of 1,024, 483
  and 441 for the first three measures. Scope leaves cells outside the pivot range in place.
  Excel saved a grand count of 5,389 while Calc recomputes 5,388. The cache includes an empty
  string counted as a project in the saved DOE group.
  [ExcelPivotTableSample.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ExcelPivotTableSample.xlsx)
  has a cross-tabulated pivot on `Tabelle2`. Filtering its row field to `c` gives 3 for 3 Jan
  and 3 overall in both viewers. Scope retains the authored 1 Jan column with empty results;
  Calc removes it. Filtering the column field `Field3` to 3 Jan also shows just `c` with a total
  of 3 in both viewers. Scope retains the authored column positions and can combine the row
  and column filters. On `Tabelle3`, changing the saved page filter to 12 Nov restores the
  previously omitted row `y` with a total of 22 in Scope and Calc. Scope can restore the saved
  selection and extend the recalculated pivot into empty cells while protecting adjacent data.
  Scope can filter a nested text row field for pivots that store two row fields and normal Count
  or Sum measures in the columns. It reads the saved records only on first use. On the projects
  workbook, `Project Status = Cancelled` totals 169, 65 and 74 for the first three measures.
  Calc reaches those totals when all affected row groups are expanded. Scope includes all
  matching records regardless of the displayed expansion state.
  Scope applies explicitly defined workbook pivot styles to headers, totals, stripes and body
  regions. A copy of the Apache POI workbook with its style defined explicitly shows the
  themed blue header and total fills and preserves direct cell formatting. In that copy, the
  bold 3 Jan label can overflow the saved column width with the available substitute face.
  Scope resolves the 84 built-in pivot style names against the workbook theme using the Apache
  POI preset definitions. On the original workbook, the `PivotStyleLight16` result area matches
  the explicitly styled copy pixel for pixel. In the projects workbook, the DPW heading uses
  the preset's bold label and blue underline. Saved row items also identify nested headings,
  subtotal rows and blank separators. The information view still reports unavailable parts.
  The page picker starts with the saved members checked. Choosing 11 and 12 Nov in the Apache
  POI workbook produces rows `x` and `y` with a total of 33 in Scope and Calc.
  Scope resolves shared numeric cache items and computes weighted averages, minimums, maximums
  and numeric counts. In the Calc re-save, selecting all page values gives row averages of 16.5
  and 33 and a weighted grand average of 22 in both viewers.
- Next: implement the omitted pivot style regions and multi-member filters on other axes.
  Check additional summary functions when a producer workbook exercises them. Keep formulas inert.
- Done when: the viewer exposes supported pivot field controls, with unsupported filtering or
  aggregation reported explicitly.

### app.scope.xlsx.004 — Preserve named styles in structured tables

- Evidence: [BookTour.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/BookTour.xlsx)
  names `TableStyleDark11` for `FY months!A2:C14`. Both viewers previously showed a plain
  background. Scope now shows the orange header and blue bands defined by the workbook theme.
  Calc still displays plain cells. The published Budget workbook supplies the custom
  `Simple Monthly Budget` style for the income and expenses tables. Scope reads its workbook
  definitions and keeps directly authored fonts, fills and borders. Styles apply to tables
  without an AutoFilter and to sparse cells inside the table range.
- Per-column differential formats remain open. BookTour's Bike Rating table stores centering in
  the data column DXFs and repeats it in the cell XF. Its Sales table stores the dollar format in
  data and totals column DXFs and repeats it in the cell XF. Those two sheets already show these
  properties through cell styles. The `tableStyle.xlsx` example saves a distinct totals DXF for
  each column of `B2:E7`. Use a case where the table definition supplies formatting on its own
  to validate precedence and appearance. The information view identifies named styles with
  omitted formatting.
- Done when: table-specific appearance matches its saved style and any omitted effects are reported.

### app.scope.xlsx.005 — Expose worksheet data validation

- On `Products2!G2` and `G5`, Scope and Calc show the same three product categories and five
  amounts. Scope opens the saved lists by mouse or Alt+Down and keeps the selected cell's saved
  value. Standard and extended literal lists are covered, including disjoint ranges and escaped
  text. [BookTour.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/BookTour.xlsx)
- On `County Ranking`, Scope reads saved choices from names that refer to cell ranges or table data
  columns. Like Calc, it opens the 52-region list with Washington visible and shows 14 measures and
  16 years. Home and End reach the limits of a long list, and Escape closes it.
  [dataValidationTableRange.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/dataValidationTableRange.xlsx)
- The list at `G9` depends on a formula. Scope identifies the unavailable list and displays the saved
  cell value. Check workbooks with saved validation prompts and other rule types.

### app.scope.xlsx.006 — Render horizontal worksheet bar charts

- On `County Ranking`, Scope previously left the chart area blank. It now renders both saved
  overlapping series with the cached title and the saved category order. The first county is
  Okanogan, and both Scope and Calc highlight King and Snohomish in yellow.
  [dataValidationTableRange.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/dataValidationTableRange.xlsx)
- The regression checks that the two series overlap, retain their authored fills, and put the
  highlighted category above the second category on the reversed axis.

### app.scope.xlsx.007 — Preserve styled runs within worksheet strings

- On the `Home` sheet, Scope and Calc now show Worksheet and Home in bold within their
  surrounding regular text. The regression covers shared and inline strings, multibyte
  characters, and the same emphasis in the text view.
  [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
- The `Exp1!A26` footnote italicizes Recte while leaving the adjacent text upright.
  On Linux, Scope uses Liberation Serif when Times New Roman is unavailable.
  [Tables.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/Tables.xlsx)

### app.scope.xlsx.008 — Render anchored worksheet shapes

- On `Home`, Scope leaves the title and the labels in the Worksheet column blank. Calc draws
  17 saved text shapes. The workbook includes rounded title and navigation shapes, worksheet
  anchors and links to named tabs.
  [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx)
- Compare the saved labels, anchors and internal navigation against Calc.

- Scope now renders the title, button labels and rounded shapes.
  On the original workbook, clicking Products1 then Home opens the saved destination tabs.
  Gradient and 3D effects, some label alignment and external links remain different from Calc.

### app.scope.xlsx.009 — Open dedicated chart sheets

- A chartsheet used to reject the whole workbook. Scope now opens its saved tab, draws
  its absolute anchor without worksheet headers and keeps ordinary worksheets accessible.
- In [chart_sheet.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/chart_sheet.xlsx), both Scope and Calc start on Chart1 and show
  the two colored series and four implicit category labels. Calc's automatic axis adds a
  tick above the largest value. Scope ends the scale at that value.
- Dedicated chart sheets stay accessible even when the viewer cannot render their chart type.
  Stacked bars and the saved pivot chart in WithChartSheet.xlsx are covered below.

### app.scope.xlsx.010 — Render XY scatter charts

- In [DataTableCities.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/DataTableCities.xlsx), both readers now show longitude and latitude on independent scales,
  with the same authored bounds, degree labels and unconnected city markers. Scope reads
  signed coordinates from worksheet ranges and cached chart values.
- [SimpleScatterChart.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/SimpleScatterChart.xlsx) shows the points (0, 0.5) and (1, 1.5) on its dedicated chart sheet
  in both readers. Automatic bounds, legend placement, automatic titles and smooth curves
  still differ.

### app.scope.xlsx.011 — Render stacked bars and cached pivot charts

- [WithChartSheet.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/WithChartSheet.xlsx) now shows six saved columns on Chart2, grouped under 2005, 2006 and 2007.
  Scope retains the authored gray plot area, violet columns and black borders. Calc rebuilds
  the chart from the pivot and shows a different scale and values.
- The regression checks that actual stacked series share the same slots, positive and negative
  segments accumulate separately, and percentage stacks normalize each category.

### app.scope.xlsx.012 — Render pie and doughnut charts

- [WithThreeCharts.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/WithThreeCharts.xlsx) shows the same six separated slices, title, colors and category numbers in Scope and Calc.
- A doughnut regression checks the hole, first slice angle, per-point colors and explosion
  overrides. The renderer also handles multiple rings and chart-level labels.
- Three-dimensional pie effects, individual label positions and exact legend typography
  remain to be compared.

### app.scope.xlsx.013 — Resolve case variations in worksheet package paths

- [123233_charts.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/123233_charts.xlsx) refers to Sheet1.xml with an uppercase S and stores the relationship part as sheet1.xml.rels.
  Scope previously left all four charts blank. It now resolves the parts and draws the four charts
  like Calc, including the Revenue pie with five saved product groups, colors and rotation.
- The archive regression covers exact paths, unique ASCII case variants and ambiguous variants.
  Line styles and axis titles still differ on the same workbook.

### app.scope.xlsx.014 — Render worksheet area charts

- [WithThreeCharts.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/WithThreeCharts.xlsx) now shows the two area series on Sheet3. Scope and Calc put the red Squares series in front
  of Base Numbers and use categories 1 through 6. The saved values rise from 25 to 100.
- The regression covers overlaid areas, signed values and missing points. Scope also supports
  stacked and percent-stacked areas. Calc uses a gradient and extends this chart axis to 120.

### app.scope.xlsx.015 — Honor line series styles and chart axis titles

- The line chart on Sheet2 of WithThreeCharts.xlsx now has the same blue squares, red diamonds
  and numbered category ticks as Calc.
- On [123233_charts.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/123233_charts.xlsx), Scope uses the five saved series colors and puts Year below the plot and Revenue
  alongside the value axis. Year previously appeared as the chart title.
- The regression checks explicit marker suppression, an authored line width and color,
  distinct chart and axis titles, and ordinal categories. Automatic axes and smoothed
  segments still need comparison.

### app.scope.xlsx.016 — Render saved worksheet sparklines

- In [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx), both readers display ten four-column sparklines at G3:G12 of Basic features, using the red,
  green and gold roles declared by the group. Scope draws the indexed red low marker. Calc shows
  that marker in black. Both keep G13 empty because its saved destination has no source range.
- The regression checks an otherwise empty destination, a signed column and a line with markers
  and a spanned blank. Date-axis spacing and recalculation after sheet filters still need comparison.

### app.scope.xlsx.017 — Render rotated worksheet text

- On Basic features of [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx), the merged label A15:A19 now reads vertically inside its green cell in both viewers.
  Scope retains the authored right alignment, wrapping and white lettering.
- Regressions cover both right-angle directions and a direct zero rotation overriding an inherited
  angle. Stacked upright characters still use the simplified-style notice.

### app.scope.xlsx.018 — Render three-dimensional pie charts

- On Basic features of [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx), both readers show the four labeled slices, tilted face, shaded front wall and green chart background.
  Scope retains the authored slice gradients and camera rotation, with small differences in size and title typography.
- The regression checks three drawing gradient stops, the saved rotation and depth, the background fill,
  and the wall pixels. Exploded side faces and other three-dimensional chart types remain open.

### app.scope.xlsx.019 — Render three-dimensional line ribbons

- In Basic features of [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx), both readers show four gradient ribbons over ten categories on the dark green chart. Scope retains
  their distinct depth positions and reads the saved worksheet values.
- The regression checks camera settings, the absence of an explicitly disabled outline and both
  visible ribbons. Perspective, automatic scaling and gridline styling still differ from Calc.

### app.scope.xlsx.020 — Honor worksheet shape fills and text alignment

- On the Home sheet of [ConditionalFormattingSamples.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ConditionalFormattingSamples.xlsx), the navigation buttons now use the light blue tint declared by the workbook, center their labels
  and show Compare to totals in full, as in Calc. Internal links remain functional.
- Scope reads linear gradients, explicit no-fill and no-outline styles, and inline text colors.
  In the feature demo this restores the authored light green background behind the equation.
  Equation structure, shape rotation and some drawing effects remain open.

### app.scope.xlsx.021 — Lay out worksheet drawing equations

- In Basic features of [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx), the equation under the green heading now displays its exponents and stacked factorial fractions.
  Calc leaves the equation area blank on this file. Scope previously flattened the symbols into
  a single text run.
- The regression paints an exponent and a fraction from OOXML math markup. Standalone equations
  support text, fractions and paired scripts. Other math structures and inline equations remain open.

### app.scope.xlsx.022 — Preserve worksheet drawing rotation and absolute anchors

- In Basic features of [LIBRE_OFFICE-128382-0.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/LIBRE_OFFICE-128382-0.xlsx), the Diagonal text box now uses its stored angle of about seven degrees. Its transparent
  fill keeps the worksheet visible underneath.
- The regression paints outside the original unrotated bounds and checks the corresponding
  hit area and a saved absolute transform. Grouped and flipped drawings remain open.

### app.scope.xlsx.023 — Open wide worksheets and follow saved cell links

- The original [KYC workbook](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/CVLKRA-KYC_Download_File_Structure_V3.1.xlsx) reaches column XFD on Company Type. Scope now opens the whole workbook and keeps wide
  cells, column defaults and merges at their stored addresses. An isolated far-away empty column
  style still leaves the initial grid compact.
- Ctrl-clicking UPDATE FLAG at `KYC!B3` opens `KYC Update Type!A1` in Scope and Calc. Scope also
  supports Ctrl+Enter from the grid and the Follow Cell Link command. Tests cover a multi-cell link,
  a web link, a disallowed local file target and navigation to the last worksheet column.

### app.scope.xlsx.024 — Honor chart legends below the plot and saved automatic titles

- On [SimpleScatterChart.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/SimpleScatterChart.xlsx), both readers show Y as the automatic chart title and center the blue Y legend below the axes.
  Scope previously omitted the title and drew the legend on the right. The horizontal axis still
  ends at 1 in Scope and 1.2 in Calc when the workbook leaves the upper bound automatic.
- The regression paints both bottom legend markers and checks automatic titles when explicitly
  enabled or deleted. Legends save room for the plot and wrap by series name. Other cartesian
  legend positions and overlays remain open.

### app.scope.xlsx.025 — Accept integer frozen panes stored as decimal numbers

- The original [65016.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/65016.xlsx) saves `ySplit="2.0"` on Splits. Scope previously rejected the workbook and now keeps rows 1 and 2
  pinned when the body scrolls past row 30, as in Calc. The regression checks both decimal split
  axes, the frozen active pane and the scrolling origin. The workbook's separate chart provides no
  series values. Calc draws an empty value axis there and Scope leaves that chart area blank.
