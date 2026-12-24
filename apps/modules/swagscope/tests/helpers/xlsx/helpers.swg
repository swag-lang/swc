#global internal

using Core, Gui

// Repackages a producer-style workbook with one controlled XML change.
func formattedWorkbookVariant(part: string, before, after: string, replacePart = false, otherPart = "", otherText = "")->String
{
    let source  = scopeTestFixturePath("xlsx/formats.xlsx")
    let archive = expect Archive.Zip.load(source)
    var entries: Array!{ZipFixtureEntry}
    for item in archive.entries
    {
        var entry: ZipFixtureEntry
        entry.name  = item.path
        entry.plain = expect Archive.Zip.loadEntry(source, item)
        if item.path == part
        {
            var text = String.from(cast(string, entry.plain.toSlice()))
            if replacePart
            {
                text = after
            }
            else
            {
                text.replace(before, after)
            }

            entry.plain.clear()
            entry.plain.add(text.toSlice())
        }

        if otherPart.count and item.path == otherPart
        {
            entry.plain.clear()
            entry.plain.add(String.from(otherText).toSlice())
        }

        entry.packed = entry.plain
        entries.add(entry)
    }

    let path = Gui.Testing.tempFilePath("scope-xlsx-formats-", ".xlsx")
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}

// Fires the timer of a workbook search until it completes.
func completeWorksheetFind(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchTimer == null)
}

func worksheetPrintTestPackage(pageLayout = "", otherPageLayout = "")->String
{
    const Workbook  = """
        <workbook><bookViews><workbookView activeTab='1'/></bookViews><sheets>
          <sheet name='Other' id='a'/><sheet name="Team, O'Brien" id='b'/>
        </sheets><definedNames>
          <definedName name='_xlnm.Print_Area' localSheetId='0'>Other!$A$1:$A$2,Other!$H$6:$H$7</definedName>
          <definedName name='_xlnm.Print_Titles' localSheetId='0'>Other!$A$1:$A$2</definedName>
          <definedName name='_xlnm.Print_Area' localSheetId='1'>'Team, O''Brien'!$B$3:$D$84</definedName>
          <definedName name='_xlnm.Print_Titles' localSheetId='1'>'Team, O''Brien'!$A:$A,'Team, O''Brien'!$1:$2</definedName>
        </definedNames></workbook>"""
    const Relations = """
        <Relationships>
          <Relationship Id='a' Type='local/worksheet' Target='worksheets/other.xml'/>
          <Relationship Id='b' Type='local/worksheet' Target='worksheets/print.xml'/>
        </Relationships>"""
    const Other     = """
        <worksheet><sheetData><row r='7'><c r='H7' t='inlineStr'><is><t>Other sheet</t></is></c></row></sheetData>"""
    const Sheet     = """
        <worksheet><cols><col min='3' max='3' hidden='1'/></cols><sheetData>
          <row r='1'><c r='B1' t='inlineStr'><is><t>Team title</t></is></c></row>
          <row r='2' hidden='1'><c r='B2' t='inlineStr'><is><t>Hidden title</t></is></c></row>
          <row r='3'><c r='A3' t='inlineStr'><is><t>Before area</t></is></c>
            <c r='B3' t='inlineStr'><is><t>First body entry</t></is></c>
            <c r='C3' t='inlineStr'><is><t>Hidden column</t></is></c></row>
          <row r='42'><c r='D42' t='inlineStr'><is><t>Second page body</t></is></c></row>
          <row r='84'><c r='B84' t='inlineStr'><is><t>Last body entry</t></is></c></row>
          <row r='85'><c r='B85' t='inlineStr'><is><t>After area</t></is></c></row>
          <row r='125'><c r='B125' t='inlineStr'><is><t>Outside area on page four</t></is></c></row>
        </sheetData>"""
    var active = String.from(Sheet)
    active += pageLayout
    active += "</worksheet>"
    var other = String.from(Other)
    other += otherPageLayout
    other += "</worksheet>"
    let bytes = storedZipBytes([
        {name: "xl/workbook.xml",            bytes: cast([..] const u8, Workbook)},
        {name: "xl/_rels/workbook.xml.rels", bytes: cast([..] const u8, Relations)},
        {name: "xl/worksheets/other.xml",    bytes: other.toSlice()},
        {name: "xl/worksheets/print.xml",    bytes: active.toSlice()}])
    let path = Gui.Testing.tempFilePath("scope-xlsx-print-area-", ".xlsx")
    discard expect File.writeAllBytes(path, bytes.toSlice())
    return path
}

func worksheetPrintLayoutTestPackage()->String
{
    const Saved   = """
        <pageMargins left='0.5' right='1' top='0.75' bottom='1.25' header='0.25' footer='0.25'/>
        <pageSetup paperSize='1' orientation='landscape'/>"""
    const Invalid = """
        <pageMargins left='NaN' right='-1' top='1e16' bottom='Infinity' header='0.25' footer='0.25'/>
        <pageSetup paperSize='999' orientation='sideways'/>"""
    return worksheetPrintTestPackage(Saved, Invalid)
}
