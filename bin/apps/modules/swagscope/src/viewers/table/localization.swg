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
    err_TooLarge:           string = "the table exceeds the 512 MiB input limit or 1 GiB row index limit"
    err_TooManyColumns:     string = "the tabular viewer accepts up to 256 columns"
    err_UnclosedQuote:      string = "a quoted field reaches the end of the file"
    err_SourceChanged:     string = "the table changed after its row offsets were read"
    ui_Name:                string = "Table"
}

private const FrenchStringsName = "lang/fr/scope.table.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.table.tweak")

private var g_Texts: Texts

// Returns the visible strings of the tabular-text viewer in the active language.
func texts()->*const Texts => ref g_Texts

// Registers this viewer's string table with the application.
func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.table")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
