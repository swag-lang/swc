#global internal
#global namespace Viewers.Xlsx

using Core, Gui

struct Texts
{
    ui_StylesSimplified:          string = " · some cell styles simplified"
    ui_OneDrawingOmitted:         string = " · 1 drawing not shown"
    ui_DrawingsOmitted:           string = " · % drawings not shown"
    ui_DrawingsSimplified:        string = " · some drawings simplified"
    ui_ChartGroupsOmitted:        string = "Not drawn: % groups"     // Names the chart group families this viewer leaves out, such as "area".
    ui_ChartPartsOmitted:         string = "Not drawn: %"            // Names the parts of a chart this viewer leaves out, such as "trendlines".
    ui_ChartTrendlines:           string = "trendlines"
    ui_ChartErrorBars:            string = "error bars"
    ui_ChartKindLine:             string = "line"
    ui_ChartKindColumn:           string = "column"
    ui_ChartKindArea:             string = "area"
    ui_ChartKindScatter:          string = "scatter"
    ui_ChartKindPie:              string = "pie"
    ui_ChartKindOther:            string = "other"
    ui_ChartSheet:                string = "Chart sheet"
    ui_ChartSheetUnavailable:     string = "Chart sheet · chart unavailable"
    ui_Grid:                      string = "Show Worksheet Grid"
    ui_ReadText:                  string = "Read Worksheet as Text"
    ui_ReadNote:                  string = "Read Cell Note"
    ui_InspectFormula:            string = "Inspect Cell Formula"
    ui_CopyFormula:               string = "Copy Formula"
    ui_FormulaSourceUnavailable:  string = "No formula source is stored in this cell."
    ui_NoSavedFormulaValue:       string = "No saved result."
    ui_EmptySavedFormulaValue:    string = "The saved result is empty."
    ui_SavedFormulaValue:         string = "Saved result · %"
    ui_FollowLink:                string = "Follow Cell Link"
    ui_CopyCell:                  string = "Copy Cell Value"
    ui_CopyRange:                 string = "Copy Selected Range"
    ui_FilterColumn:              string = "Filter Column %"
    ui_FilterValue:               string = "Enter a cell value to keep matching rows. Leave empty to clear this filter."
    ui_SavedFilterVisibility:     string = "This workbook uses a filter type that Swag Scope cannot edit. The saved row visibility is preserved."
    ui_FilterComparison:          string = "Use =, <>, <, <=, > or >=. Join two conditions with && (both) or || (either). Clear the field to remove the filter."
    ui_FilterDates:               string = "Enter comma-separated dates, such as 2024, 2024-06 or 2024-06-15. Clear the field to remove the filter."
    ui_InvalidFilter:             string = "Check the comparison operators or the dates and try again."
    ui_ApplyFilter:               string = "Apply Filter"
    ui_ClearFilter:               string = "Clear Filter"
    ui_FilterSearch:              string = "Find values"
    ui_AllowedValues:             string = "Allowed Values"
    ui_ValidationListUnavailable: string = "The source of this validation list could not be read."
    ui_ValidationListEmpty:       string = "No values are saved in this list."
    ui_FilterBlank:               string = "(Blank)"
    ui_FilterPage:                string = "%–% of % values"
    ui_FilterPrevious:            string = "Previous values"
    ui_FilterNext:                string = "Next values"
    ui_FilterEmpty:               string = "No matching values."
    cmd_GoToCell:                 string = "Go to Cell…"
    ui_GoToCell:                  string = "Go to Cell %"     // Lens row selecting the cell typed after a colon.
    ui_GoToSheetCell:             string = "Go to Cell % on %"
    ui_GoToDefinedName:           string = "Go to name % · %!%"
    ui_GoToPivot:                 string = "Go to Pivot Table %"
    ui_PivotTable:                string = "Saved pivot table"
    ui_FocusPivotGroup:           string = "Filter % to %"
    ui_AllPivotColumns:           string = "All Saved Columns"
    ui_ResetPivotColumns:         string = "Restore All Saved Columns for %"
    ui_AllPivotGroups:            string = "All Saved Groups"
    ui_ChoosePivotValues:         string = "Choose Values"
    ui_PivotAll:                  string = "(All)"
    ui_PivotNone:                 string = "(None)"
    ui_PivotMultiple:             string = "(Multiple Items)"
    ui_RestorePivotPage:          string = "Restore Saved Page Filter"
    ui_PivotNeedsSpace:           string = "The filtered pivot would overlap existing worksheet content."
    ui_ReadingPivotCache:         string = "Reading saved pivot records"
    ui_PivotCacheFailed:          string = "This pivot’s saved records could not be filtered."
    ui_ResetPivotStatus:          string = "Restore All Saved Values for %"
    ui_ResetPivotGroups:          string = "Restore All Saved Groups in %"
    ui_TableStyle:                string = "Table Style"
    ui_PivotStyle:                string = "Pivot Style"
    ui_PivotStyleLimited:         string = "% (partially displayed)"
    ui_PivotStyleOmitted:         string = "% (style unavailable)"
    ui_PivotRow:                  string = "Row field"
    ui_PivotValue:                string = "Value field"
    ui_HiddenRanges:              string = "Show Hidden Rows and Columns"
    ui_Name:                      string = "Workbook"
    ui_Previous:                  string = "Previous Sheet"
    ui_Next:                      string = "Next Sheet"
    ui_ShowHidden:                string = "Show Hidden Sheets"
    ui_Hidden:                    string = "% (hidden)"
    ui_AllHidden:                 string = "All sheets in this workbook are hidden."
    ui_Cell:                      string = "% cell"
    ui_Cells:                     string = "% cells"
    ui_Preparing:                 string = "Preparing workbook"
    ui_Details:                   string = "Workbook · % sheets · % cells"
    ui_FormatsOmitted:            string = " · % number formats not shown"
    ui_FormatNotice:              string = "Some cells use number formats this viewer cannot show; their stored values are displayed."
    ui_True:                      string = "TRUE"
    ui_False:                     string = "FALSE"
    ui_FormulaUnavailable:        string = "[Formula result unavailable]"
    err_Changed:                  string = "The workbook changed. Reopen it to read the current file."
    err_Invalid:                  string = "This workbook has a damaged structure."
    err_PrintTooLarge:            string = "This worksheet exceeds the grid printing limit."
    err_TooLarge:                 string = "This workbook is too large to open safely."
}

private const FrenchStringsName = "lang/fr/scope.xlsx.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.xlsx.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.xlsx")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
