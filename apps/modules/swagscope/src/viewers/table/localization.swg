#global internal
#global namespace Viewers.Table

using Core, Gui

// Visible strings of the tabular-text viewer.
struct Texts
{
    ui_Column:              string = "Column %"
    ui_Row:                 string = "1 row"
    ui_Rows:                string = "% rows"
    ui_IndexingRows:        string = "% available · Indexing…"
    ui_OneColumn:           string = "1 column"
    ui_Columns:             string = "% columns"
    ui_SemicolonKind:       string = "Semicolon-separated"
    ui_PipeKind:            string = "Pipe-separated"
    ui_KindText:            string = "text"
    ui_KindInteger:         string = "integer"
    ui_KindDecimal:         string = "decimal"
    ui_KindDate:            string = "date"
    ui_RowAt:               string = "row %"
    ui_Range:               string = "% to %"             // Smallest and largest quantity of a column, in the information sheet.
    ui_Mean:                string = "mean %"             // Mean of the quantities of a column.
    ui_Empty:               string = "% empty"            // Count of empty cells of a column.
    ui_Inconsistent:        string = "% inconsistent"     // Count of non-empty values that contradict the inferred column kind.
    ui_MoreColumns:         string = "% more columns"     // Columns the information sheet does not profile.
    ui_Profiling:           string = "Profiling columns"  // Shown while a worker counts what the columns hold.
    ui_ProfileFailed:       string = "Columns could not be profiled"
    ui_CopyRows:            string = "Copy Rows"          // Lens command copying the selected rows, or the focused one, as tab-separated text.
    ui_CopyRowsNames:       string = "Copy Rows with Column Names"     // The same, after a line of column names.
    ui_CopyColumn:          string = "Copy Column %"      // Lens command copying the values of the column the table is sorted on.
    ui_GoToRow:             string = "Go to Row %"        // Lens row moving the table to the row typed after a colon, as the row readout counts it.
    ui_ColumnFrequencies:   string = "Column Frequencies"
    ui_FirstRecordAsData:   string = "Use First Record as Data"
    ui_FirstRecordAsHeader: string = "Use First Record as Header"
    ui_FrequencyScope:      string = "% of % source rows analyzed"
    ui_FrequencyDistinct:   string = "Distinct values · %"
    ui_FrequencyTooMany:    string = "More than % distinct values"
    ui_FrequencyDisplayed:  string = "Showing the % most frequent values"
    ui_FrequencyCountShare: string = "% · % %"
    ui_FrequencyEmpty:      string = "(Empty cell)"
    ui_RowsOf:              string = "% of %"           // Lines a filter keeps, before the count of rows of the file.
    ui_ArrangingRows:       string = "% · Filtering and sorting…"     // Readout while a worker answers the filters and the sort keys.
    ui_SourceRowAt:         string = "source row %"     // Row of the file under the keyboard, once sorting or filtering makes it differ from the line.
    ui_NoRowMatches:        string = "No row matches the filters"
    ui_GoToSourceRow:       string = "Go to Source Row %"     // Lens row for a row counted in the file rather than on screen.
    ui_SourceRowHidden:     string = "Source Row % · filtered out"
    ui_GoToColumn:          string = "Go to Column %"
    cmd_GoToSourceRow:      string = "Go to Source Row…"
    cmd_GoToColumn:         string = "Go to Column…"
    cmd_MoveCell:           string = "Move Current Cell"
    ui_FilterContains:      string = "% contains %"     // Chip of a filter: a column and the text looked for.
    ui_FilterExcludes:      string = "% without %"
    ui_FilterEmpty:         string = "% is empty"
    ui_FilterNotEmpty:      string = "% is not empty"
    ui_FilterColumn:        string = "Filter…"     // Command asking for a condition on one column.
    ui_FilterNamed:         string = "Filter %…"
    ui_FilterTitle:         string = "Filter %"     // Title of the box asking for a condition on one column.
    ui_FilterHelp:          string = "Text to find, or start with !, =, !=, <, >, <=, >=. Use /…/ for an expression."
    ui_FilterHelpTyped:     string = "A comparison such as >=10 or <=20, =value, !=value, or text to find."
    err_FilterText:         string = "Write a value after the sign, or a valid expression between slashes."
    err_FilterQuantity:     string = "This column compares with a number."
    err_FilterDate:         string = "This column compares with a day, such as 2026-01-31."
    err_FilterTooComplex:   string = "the expression needs too much work on a cell of this table"
    ui_FilterTo:            string = "Filter to %"     // Keeps the rows holding the value of the pointed cell.
    ui_FilterOut:           string = "Filter Out %"
    cmd_RemoveFilter:       string = "Remove Filter…"
    ui_ClearFilters:        string = "Clear Filters"
    cmd_ThenBy:             string = "Then Sort by Column…"
    ui_ThenBy:              string = "then % %"     // Chip of a further sort key: a column and an arrow.
    ui_ThenAscending:       string = "Then Ascending Order"     // Orders by this column the rows the current sort leaves equal.
    ui_ThenDescending:      string = "Then Descending Order"
    ui_RemoveSort:          string = "Remove This Sort Column"
    ui_ClearSort:           string = "Return to File Order"
    ui_ColumnsCommand:      string = "Columns…"
    ui_ColumnsTitle:        string = "Columns"
    cmd_ColumnOptions:      string = "Column Options…"
    ui_NamedOptions:        string = "Column Options %"
    ui_ColumnPlace:         string = "Place"     // Heading over moving, freezing and sizing one column.
    ui_MoveLeft:            string = "Move Left"
    ui_MoveRight:           string = "Move Right"
    cmd_MoveColumn:         string = "Move Column…"
    ui_FreezeColumns:       string = "Freeze up to This Column"     // Keeps this column and the ones before it in place while the others scroll.
    ui_FitColumn:           string = "Fit Width to Content"
    cmd_ColumnWidth:        string = "Column Width…"
    ui_HideColumn:          string = "Hide Column"
    cmd_ShowColumn:         string = "Show or Hide Column…"
    ui_ShowNamed:           string = "Show %"
    ui_HideNamed:           string = "Hide %"
    ui_HiddenColumn:        string = "1 hidden column"
    ui_HiddenColumns:       string = "% hidden columns"
    ui_ShowAllColumns:      string = "Show All Columns"
    ui_ResetColumns:        string = "Reset Columns"
    ui_RowNumbers:          string = "Source Row Numbers"
    ui_ExportRows:          string = "Export Visible Rows…"
    ui_StopExport:          string = "Stop Export"
    ui_Exporting:           string = "exporting…"
    ui_ExportedRow:         string = "1 row exported"
    ui_ExportedRows:        string = "% rows exported"
    ui_ExportFailed:        string = "The rows could not be exported"
    err_ExportOverSource:   string = "an export cannot replace the file being read"
    err_TooLarge:           string = "the table exceeds the 512 MiB input limit or 1 GiB row index limit"
    err_TooManyColumns:     string = "the tabular viewer accepts up to 256 columns"
    err_UnclosedQuote:      string = "a quoted field reaches the end of the file"
    err_SourceChanged:      string = "the table changed after its row offsets were read"
    ui_Name:                string = "Table"
}

private const FrenchStringsName = "lang/fr/scope.table.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.table.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the tabular-text viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Registers this viewer's string table with the application.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.table")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
