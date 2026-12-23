#global private

using Core, Gui.Testing, Viewers

private func rulesWorkbook(content: string)->Xlsx.Workbook
{
    let parts = [{name: "mimetype", value: "application/vnd.oasis.opendocument.spreadsheet"},
                 {name: "content.xml", value: content}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.name
        entry.plain.add(part.value)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-ods-rules-", ".ods")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return expect Ods.load(path)
}

// The style that the conditions of a cell apply, by its fill.
private func ruleFill(sheet: *const Xlsx.Sheet, row, column: u32)->u32
{
    let cell   = sheet.cellAt({row, column})
    let number = cell and cell.numeric ? cell.number : Swag.F64.NaN
    let style  = sheet.conditionalVisual({row, column}, number).style
    return style ? style.fill : 0
}

private const RuleStyles = """
    <automatic-styles>
      <style style:name="Hit_20_One" style:display-name="Hit One" style:family="table-cell">
        <table-cell-properties background-color="#ffeb9c"/><text-properties color="#9c0006" font-weight="bold"/></style>
      <style style:name="Two" style:family="table-cell"><table-cell-properties background-color="#c6efce"/></style>
    </automatic-styles>"""

// Calc's gallery of rules shows what the same workbook shows as XLSX.
#test
{
    let book   = expect Ods.load(scopeTestFixturePath("ods/rules-gallery.ods"))
    let source = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/rules-gallery.xlsx"))
    Swag.require(book.sheets.count == source.sheets.count)
    for ref sheet, index in source.sheets
    {
        let copy = ref book.sheets[index]
        Swag.require(copy.dataBars.count == sheet.dataBars.count)
        Swag.require(copy.validationLists.count == sheet.validationLists.count)
        Swag.require(not copy.simplifiedStyles)
        for bar, at in sheet.dataBars
        {
            Swag.require(copy.dataBars[at].color == bar.color)
            Swag.require(copy.dataBars[at].lower == bar.lower and copy.dataBars[at].upper == bar.upper)
        }

        for ref row in sheet.rows
        {
            for ref cell in row.cells where cell.numeric
            {
                let address = Xlsx.Address{row.index, cell.column}
                let shown   = unwrap copy.cellAt(address)
                Swag.require(shown.numeric and shown.number == cell.number)
                let wanted = sheet.conditionalVisual(address, cell.number)
                let visual = copy.conditionalVisual(address, shown.number)
                Swag.require(visual.fill == wanted.fill)
                Swag.require(visual.iconSet == wanted.iconSet and visual.iconIndex == wanted.iconIndex)
                Swag.require((visual.style ? visual.style.fill : 0) == (wanted.style ? wanted.style.fill : 0))
            }
        }
    }
}

// Calc's sparklines keep their cells, values, colors and marks.
#test
{
    let book   = expect Ods.load(scopeTestFixturePath("ods/sparklines-tables.ods"))
    let source = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/sparklines-tables.xlsx"))
    let copy   = ref book.sheets[0]
    let sheet  = ref source.sheets[0]
    Swag.require(sheet.sparklines.count == 12 and copy.sparklines.count == 12)
    Swag.require(copy.columns.count >= 9 and not copy.simplifiedStyles)
    for ref spark, index in sheet.sparklines
    {
        let shown = ref copy.sparklines[index]
        Swag.require(shown.address == spark.address and shown.values.count == 5)
        for value, at in spark.values
        {
            Swag.require(shown.values[at] == value)
        }

        let wanted = ref sheet.sparklineGroups[spark.group]
        let group  = ref copy.sparklineGroups[shown.group]
        Swag.require(group.kind == wanted.kind and group.ink == wanted.ink and group.marks == wanted.marks)
        Swag.require(group.high == wanted.high and
                     group.negative == wanted.negative and
                     group.axis == wanted.axis)
        Swag.require(Math.abs(group.weight - wanted.weight) < 0.01)
    }
}

// Each condition of Calc styles its cells, the first match of a format wins, and quoted sheet names and
// references that count from the base cell resolve.
#test
{
    let book  = rulesWorkbook(Format.toString("""
        <document-content>%<body><spreadsheet><table table:name="Q1 'x'.y">
          <table-row>
            <table-cell office:value-type="float" office:value="3"><p>3</p></table-cell>
            <table-cell office:value-type="float" office:value="5"><p>5</p></table-cell>
            <table-cell office:value-type="string"><p>Alpha</p></table-cell>
            <table-cell office:value-type="string" office:string-value="" calcext:value-type="error"><p>#N/A</p></table-cell>
            <table-cell office:value-type="float" office:value="7"><p>7</p></table-cell>
            <table-cell office:value-type="float" office:value="7"><p>7</p></table-cell>
            <table-cell office:value-type="date" office:date-value="2026-12-22"><p>x</p></table-cell>
          </table-row>
          <table-row>
            <table-cell office:value-type="float" office:value="9"><p>9</p></table-cell>
            <table-cell office:value-type="float" office:value="4"><p>4</p></table-cell>
            <table-cell office:value-type="string"><p>say "hi"</p></table-cell>
            <table-cell office:value-type="string"><p>fine</p></table-cell>
            <table-cell office:value-type="float" office:value="7"><p>7</p></table-cell>
            <table-cell office:value-type="float" office:value="8"><p>8</p></table-cell>
            <table-cell office:value-type="date" office:date-value="2026-12-19T12:00:00"><p>x</p></table-cell>
          </table-row>
          <calcext:conditional-formats>
            <calcext:conditional-format calcext:target-range-address="'Q1 ''x''.y'.A1:'Q1 ''x''.y'.A2">
              <calcext:condition calcext:apply-style-name="Hit One" calcext:value="&gt;8" calcext:base-cell-address="'Q1 ''x''.y'.A1"/>
              <calcext:condition calcext:apply-style-name="Two" calcext:value="between(1,10)" calcext:base-cell-address="'Q1 ''x''.y'.A1"/>
            </calcext:conditional-format>
            <calcext:conditional-format calcext:target-range-address="'Q1 ''x''.y'.B2:'Q1 ''x''.y'.B2 'Q1 ''x''.y'.B1">
              <calcext:condition calcext:apply-style-name="Two" calcext:value="formula-is([.B1]&gt;[.A1])" calcext:base-cell-address="'Q1 ''x''.y'.B1"/>
            </calcext:conditional-format>
            <calcext:conditional-format calcext:target-range-address="'Q1 ''x''.y'.C1:'Q1 ''x''.y'.C2">
              <calcext:condition calcext:apply-style-name="Two" calcext:value="begins-with(&quot;al&quot;)" calcext:base-cell-address="'Q1 ''x''.y'.C1"/>
              <calcext:condition calcext:apply-style-name="Hit One" calcext:value="=&quot;say &quot;hi&quot;&quot;" calcext:base-cell-address="'Q1 ''x''.y'.C1"/>
            </calcext:conditional-format>
            <calcext:conditional-format calcext:target-range-address="'Q1 ''x''.y'.D1:'Q1 ''x''.y'.D2">
              <calcext:condition calcext:apply-style-name="Hit One" calcext:value="is-error" calcext:base-cell-address="'Q1 ''x''.y'.D1"/>
              <calcext:condition calcext:apply-style-name="Two" calcext:value="is-no-error" calcext:base-cell-address="'Q1 ''x''.y'.D1"/>
            </calcext:conditional-format>
            <calcext:conditional-format calcext:target-range-address="'Q1 ''x''.y'.E1:'Q1 ''x''.y'.F2">
              <calcext:condition calcext:apply-style-name="Two" calcext:value="unique" calcext:base-cell-address="'Q1 ''x''.y'.E1"/>
              <calcext:condition calcext:apply-style-name="Hit One" calcext:value="duplicate" calcext:base-cell-address="'Q1 ''x''.y'.E1"/>
            </calcext:conditional-format>
            <calcext:conditional-format calcext:target-range-address="'Q1 ''x''.y'.G1:'Q1 ''x''.y'.G2">
              <calcext:date-is calcext:style="Hit One" calcext:date="yesterday"/>
              <calcext:date-is calcext:style="Two" calcext:date="last-week"/>
            </calcext:conditional-format>
          </calcext:conditional-formats>
        </table></spreadsheet></body></document-content>""", RuleStyles))
    let sheet = ref book.sheets[0]
    Swag.require(not sheet.simplifiedStyles and sheet.visualRules.count == 11)
    Swag.require(ruleFill(sheet, 0, 0) == 0xFFC6EFCE and ruleFill(sheet, 1, 0) == 0xFFFFEB9C)
    let hit = unwrap sheet.conditionalVisual({1, 0}, 9).style
    Swag.require(hit.bold == 1 and hit.italic == -1 and hit.fontColor == 0xFF9C0006)
    Swag.require(ruleFill(sheet, 0, 1) == 0xFFC6EFCE and not ruleFill(sheet, 1, 1))
    Swag.require(ruleFill(sheet, 0, 2) == 0xFFC6EFCE and ruleFill(sheet, 1, 2) == 0xFFFFEB9C)
    Swag.require(ruleFill(sheet, 0, 3) == 0xFFFFEB9C and ruleFill(sheet, 1, 3) == 0xFFC6EFCE)
    Swag.require(ruleFill(sheet, 0, 4) == 0xFFFFEB9C and ruleFill(sheet, 1, 5) == 0xFFC6EFCE)

    // 2026-12-23 is a Wednesday, so the Saturday before it closes last week.
    let today = Time.DateTime{year: 2026, month: 12, day: 23, hour: 9}
    for row in 2_u32
    {
        let cell = unwrap sheet.cellAt({row, 6})
        Swag.require(cell.numeric and cell.text == "x")
        let style = unwrap sheet.conditionalVisual({row, 6}, cell.number, today).style
        Swag.require(style.fill == (row ? 0xFFC6EFCE : 0xFFFFEB9C))
    }
}

// Every calendar period of a date rule covers its own days.
#test
{
    let periods = [{name: "today", inside: "2026-12-23", outside: "2026-12-22"},
                   {name: "tomorrow", inside: "2026-12-24", outside: "2026-12-23"},
                   {name: "last-7-days", inside: "2026-12-17", outside: "2026-12-16"},
                   {name: "this-week", inside: "2026-12-20", outside: "2026-12-27"},
                   {name: "next-week", inside: "2026-12-27", outside: "2026-12-26"},
                   {name: "last-month", inside: "2026-11-30", outside: "2026-12-01"},
                   {name: "this-year", inside: "2026-01-01", outside: "2025-12-31"},
                   {name: "last-year", inside: "2025-01-01", outside: "2026-01-01"},
                   {name: "next-year", inside: "2027-12-31", outside: "2026-12-31"}]
    let today = Time.DateTime{year: 2026, month: 12, day: 23}
    for period in periods
    {
        let book = rulesWorkbook(Format.toString("""
            <document-content>%<body><spreadsheet><table table:name="Days"><table-row>
              <table-cell office:value-type="date" office:date-value="%"><p>a</p></table-cell>
              <table-cell office:value-type="date" office:date-value="%"><p>b</p></table-cell>
            </table-row><calcext:conditional-formats><calcext:conditional-format calcext:target-range-address="Days.A1:Days.B1">
              <calcext:date-is calcext:style="Two" calcext:date="%"/>
            </calcext:conditional-format></calcext:conditional-formats></table></spreadsheet></body></document-content>""",
                                                 RuleStyles,
                                                 period.inside,
                                                 period.outside,
                                                 period.name))
        let sheet = ref book.sheets[0]
        Swag.require(not sheet.simplifiedStyles)
        Swag.require(sheet.conditionalVisual({0, 0}, sheet.cellAt({0, 0})!.number, today).style != null)
        Swag.require(sheet.conditionalVisual({0, 1}, sheet.cellAt({0, 1})!.number, today).style == null)
    }
}

// A rule the viewer cannot apply names the sheet as simplified, whatever its kind.
#test
{
    for rule in ["<calcext:condition calcext:apply-style-name='Two' calcext:value='formula-is(SUMPRODUCT([.A1:.A2]))'/>",
                 "<calcext:condition calcext:apply-style-name='Missing' calcext:value='&gt;1'/>",
                 "<calcext:condition calcext:apply-style-name='Two' calcext:value='=[$Other.$A$1]'/>",
                 "<calcext:icon-set calcext:icon-set-type='4Rating'><calcext:formatting-entry calcext:value='0' calcext:type='percent'/></calcext:icon-set>",
                 "<calcext:color-scale><calcext:color-scale-entry calcext:value='[.A1]*2' calcext:type='formula' calcext:color='#ff0000'/><calcext:color-scale-entry calcext:value='0' calcext:type='maximum' calcext:color='#00ff00'/></calcext:color-scale>",
                 "<calcext:data-bar calcext:positive-color='#0000ff'><calcext:formatting-entry calcext:value='SUM([.A1:.A2])' calcext:type='formula'/><calcext:formatting-entry calcext:value='0' calcext:type='maximum'/></calcext:data-bar>"]
    {
        let book = rulesWorkbook(Format.toString("""
            <document-content>%<body><spreadsheet><table table:name="Plan">
              <table-row><table-cell office:value-type="float" office:value="3"><p>3</p></table-cell></table-row>
              <calcext:conditional-formats><calcext:conditional-format calcext:target-range-address="Plan.A1:Plan.A2">%</calcext:conditional-format></calcext:conditional-formats>
            </table></spreadsheet></body></document-content>""", RuleStyles, rule))
        Swag.require(book.sheets[0].simplifiedStyles)
    }
}

// Percentages and cells of the workbook limit a data bar.
#test
{
    let book  = rulesWorkbook("""
        <document-content><body><spreadsheet><table table:name="Plan">
          <table-row><table-cell office:value-type="float" office:value="0"/><table-cell office:value-type="float" office:value="30"/></table-row>
          <table-row><table-cell office:value-type="float" office:value="10"/></table-row>
          <table-row><table-cell office:value-type="float" office:value="40"/></table-row>
          <calcext:conditional-formats><calcext:conditional-format calcext:target-range-address="Plan.A1:Plan.A3">
            <calcext:data-bar calcext:max-length="80" calcext:positive-color="#0000ff" calcext:negative-color="#ff0000" calcext:gradient="false">
              <calcext:formatting-entry calcext:value="25" calcext:type="percent"/><calcext:formatting-entry calcext:value="[$Plan.$B$1]" calcext:type="formula"/></calcext:data-bar>
            <calcext:data-bar calcext:positive-color="#0000ff" calcext:show-value="false">
              <calcext:formatting-entry calcext:value="50" calcext:type="percentile"/><calcext:formatting-entry calcext:value="0" calcext:type="auto-maximum"/></calcext:data-bar>
          </calcext:conditional-format></calcext:conditional-formats>
        </table></spreadsheet></body></document-content>""")
    let sheet = ref book.sheets[0]
    Swag.require(sheet.dataBars.count == 2 and not sheet.simplifiedStyles)
    let first = sheet.dataBars[0]
    Swag.require(first.lower == 10 and
                 first.upper == 30 and
                 first.color == 0xFF0000FF and
                 first.negative == 0xFFFF0000)
    Swag.require(first.minLength == 0 and
                 Math.abs(first.maxLength - 0.8) < 0.001 and
                 not first.gradient and
                 first.showValue)
    Swag.require(sheet.dataBars[1].lower == 10 and
                 sheet.dataBars[1].upper == 40 and
                 not sheet.dataBars[1].showValue)
}

// A writer without Calc's conditional formats states its conditions in the cell styles, and Calc's own copy of
// them is not applied twice.
#test
{
    const Mapped = """
        <document-content><automatic-styles>
          <style style:name="Two" style:family="table-cell"><table-cell-properties background-color="#c6efce"/></style>
          <style style:name="ce1" style:family="table-cell"><style:map style:condition="cell-content()&gt;40" style:apply-style-name="Two" style:base-cell-address="Plan.A1"/>
            <style:map style:condition="cell-content-is-between(10,30)" style:apply-style-name="Two" style:base-cell-address="Plan.A1"/></style>
        </automatic-styles><body><spreadsheet><table table:name="Plan"><table-column table:default-cell-style-name="ce1"/>
          <table-row><table-cell office:value-type="float" office:value="50"><p>50</p></table-cell><table-cell office:value-type="float" office:value="50"><p>50</p></table-cell></table-row>
          <table-row><table-cell office:value-type="float" office:value="35"><p>35</p></table-cell></table-row>
          <table-row><table-cell table:style-name="ce1" office:value-type="float" office:value="20"><p>20</p></table-cell></table-row>
          %
        </table></spreadsheet></body></document-content>"""
    let book  = rulesWorkbook(Format.toString(Mapped, ""))
    let sheet = ref book.sheets[0]
    Swag.require(sheet.visualRules.count == 2 and not sheet.simplifiedStyles)
    Swag.require(ruleFill(sheet, 0, 0) == 0xFFC6EFCE and not ruleFill(sheet, 0, 1))
    Swag.require(not ruleFill(sheet, 1, 0) and ruleFill(sheet, 2, 0) == 0xFFC6EFCE)

    let copied = rulesWorkbook(Format.toString(Mapped, """
        <calcext:conditional-formats><calcext:conditional-format calcext:target-range-address="Plan.A1:Plan.A3">
          <calcext:condition calcext:apply-style-name="Two" calcext:value="&gt;40" calcext:base-cell-address="Plan.A1"/>
        </calcext:conditional-format></calcext:conditional-formats>"""))
    Swag.require(copied.sheets[0].visualRules.count == 1 and not copied.sheets[0].simplifiedStyles)
    Swag.require(not ruleFill(ref copied.sheets[0], 2, 0))
}

// The choices of a validation come from its own list, from fixed or relative cells, or from a named range.
#test
{
    let book  = rulesWorkbook("""
        <document-content><body><spreadsheet>
          <content-validations>
            <content-validation table:name="own" table:condition="of:cell-content-is-in-list(&quot;a;b &quot;&quot;q&quot;&quot;&quot;;&quot;c, d&quot;;5)" table:base-cell-address="Plan.A1"/>
            <content-validation table:name="sorted" table:condition="of:cell-content-is-in-list(&quot;pear&quot;;&quot;10&quot;;&quot;Apple&quot;;&quot;9&quot;)" table:display-list="sort-ascending"/>
            <content-validation table:name="hidden" table:condition="of:cell-content-is-in-list(&quot;x&quot;)" table:display-list="no"/>
            <content-validation table:name="whole" table:condition="of:cell-content-is-whole-number() and cell-content()&gt;1"/>
            <content-validation table:name="fixed" table:condition="of:cell-content-is-in-list([$'List ''s'.$A$1:.$A$3])" table:display-list="sort-ascending" table:base-cell-address="Plan.A2"/>
            <content-validation table:name="row" table:condition="of:cell-content-is-in-list([.B4:.C4])" table:base-cell-address="Plan.A4"/>
            <content-validation table:name="named" table:condition="of:cell-content-is-in-list(Picks)" table:base-cell-address="Plan.A6"/>
          </content-validations>
          <table table:name="Plan">
            <table-row><table-cell table:content-validation-name="own"/><table-cell table:content-validation-name="sorted"/><table-cell table:content-validation-name="hidden"/><table-cell table:content-validation-name="whole"/></table-row>
            <table-row table:number-rows-repeated="2"><table-cell table:content-validation-name="fixed"/></table-row>
            <table-row><table-cell table:content-validation-name="row"/><table-cell><p>r4</p></table-cell><table-cell><p>s4</p></table-cell></table-row>
            <table-row><table-cell table:content-validation-name="row"/><table-cell><p>r5</p></table-cell><table-cell><p>s5</p></table-cell></table-row>
            <table-row><table-cell table:content-validation-name="named"/></table-row>
          </table>
          <table table:name="List 's">
            <table-row><table-cell><p>two</p></table-cell></table-row><table-row><table-cell><p>One</p></table-cell></table-row><table-row><table-cell><p>three</p></table-cell></table-row>
          </table>
          <named-expressions><named-range table:name="Picks" table:base-cell-address="Plan.A1" table:cell-range-address="$'List ''s'.$A$1:.$A$3"/></named-expressions>
        </spreadsheet></body></document-content>""")
    let sheet = ref book.sheets[0]
    Swag.require(not sheet.simplifiedStyles and sheet.validationLists.count == 6)

    let own = unwrap sheet.validationAt({0, 0})
    Swag.require(own.savedRange and own.savedValues.count == 3)
    Swag.require(own.savedValues[0] == "a;b \"q\"" and own.savedValues[1] == "c, d" and own.savedValues[2] == "5")
    let sorted = unwrap sheet.validationAt({0, 1})
    Swag.require(sorted.savedValues[0] == "9" and sorted.savedValues[1] == "10")
    Swag.require(sorted.savedValues[2] == "Apple" and sorted.savedValues[3] == "pear")
    Swag.require(not sheet.validationAt({0, 2}) and not sheet.validationAt({0, 3}))

    let fixed = unwrap sheet.validationAt({2, 0})
    Swag.require(fixed == sheet.validationAt({1, 0}) and fixed.savedValues.count == 3)
    Swag.require(fixed.savedValues[0] == "One" and
                 fixed.savedValues[1] == "three" and
                 fixed.savedValues[2] == "two")
    for row in 3_u32 until 5
    {
        let vector = sheet.validationAt({row, 0})!.vector
        Swag.require(vector.sheet == 0 and vector.first == Xlsx.Address{row, 1} and vector.count() == 2)
    }

    let named = sheet.validationAt({5, 0})!.vector
    Swag.require(named.sheet == 1 and named.first == Xlsx.Address{0, 0} and named.count() == 3)
}

// Choices that a formula computes cannot be listed, and the sheet says so.
#test
{
    let book = rulesWorkbook("""
        <document-content><body><spreadsheet><content-validations>
          <content-validation table:name="computed" table:condition="of:cell-content-is-in-list(OFFSET([.A1];1;0;3;1))"/>
        </content-validations><table table:name="Plan"><table-row><table-cell table:content-validation-name="computed"/></table-row></table>
        </spreadsheet></body></document-content>""")
    Swag.require(book.sheets[0].validationLists.count == 1 and book.sheets[0].simplifiedStyles)
}

// A sparkline whose cells the viewer cannot read leaves the sheet simplified.
#test
{
    let book  = rulesWorkbook("""
        <document-content><body><spreadsheet><table table:name="Plan">
          <table-row><table-cell office:value-type="float" office:value="3"><p>3</p></table-cell></table-row>
          <calcext:sparkline-groups><calcext:sparkline-group calcext:type="column" calcext:color-series="#112233"><calcext:sparklines>
            <calcext:sparkline calcext:cell-address="Plan.D7" calcext:data-range="Plan.A1:Plan.A3"/>
            <calcext:sparkline calcext:cell-address="Plan.D8" calcext:data-range="Gone.A1:Gone.A3"/>
          </calcext:sparklines></calcext:sparkline-group></calcext:sparkline-groups>
        </table></spreadsheet></body></document-content>""")
    let sheet = ref book.sheets[0]
    Swag.require(sheet.sparklines.count == 2 and sheet.simplifiedStyles)
    Swag.require(sheet.rowCount == 8 and sheet.columns.count == 4)
    Swag.require(sheet.sparklines[0].values.count == 3 and not sheet.sparklines[1].values.count)
    Swag.require(sheet.sparklineGroups[0].kind == .Column and sheet.sparklineGroups[0].ink == 0xFF112233)
}
