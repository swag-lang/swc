#global internal
#global namespace Viewers.DiskUsage

using Core, Gui

struct Texts
{
    ui_Name:              string = "Disk Usage"
    ui_Open:              string = "Analyze Space in This Folder"
    ui_Choose:            string = "Analyze Disk Space…"
    ui_Overview:          string = "Overview"
    ui_Search:            string = "Search Results"
    ui_CloseSearch:       string = "Close Search"
    ui_Refresh:           string = "Refresh Scan"
    ui_Pause:             string = "Pause"
    ui_Resume:            string = "Resume"
    ui_Stop:              string = "Stop"
    ui_Scanning:          string = "Scanning · % files"
    ui_Restoring:         string = "Restoring scan…"
    ui_Paused:            string = "Paused · % files"
    ui_Stopped:           string = "Scan Stopped · % files"
    ui_Complete:          string = "% files"
    ui_Ntfs:              string = "NTFS (MFT)"
    ui_CheckingNtfs:      string = "Checking NTFS"
    ui_FolderScan:        string = "Folder scan"
    ui_MixedScan:         string = "NTFS (MFT) and folder scans"
    ui_Cached:            string = "Saved snapshot · % files"
    ui_CachedHint:        string = "Refresh the scan to check for changes."
    ui_LiveStale:         string = "Live updates interrupted"
    ui_Partial:           string = "% incomplete folders"
    ui_OmittedRows:       string = "% rows hidden by the display limit. Narrow the search to see them."
    ui_Amount:            string = "% analyzed"
    ui_Logical:           string = "Logical Size"
    ui_Allocated:         string = "Allocated Size"
    ui_Capacity:          string = "% free of %"
    ui_Unassigned:        string = "% of used space outside these results"
    ui_Tree:              string = "Directory Tree"
    ui_Largest:           string = "Largest Files"
    ui_Duplicates:        string = "Duplicates"
    ui_FindingDuplicates: string = "Finding duplicate files…"
    ui_FindingLargest:    string = "Ranking files by size…"
    ui_NoDuplicates:      string = "No duplicate files found."
    ui_DuplicateGroups:   string = "% duplicate groups"
    ui_DuplicateSkipped:  string = "% candidates unreadable or changed"
    ui_Export:            string = "Export Report…"
    ui_Exported:          string = "Report saved."
    ui_ClearType:         string = "Show All Types"
    ui_FilterType:        string = "Filter by Extension"
    ui_MapRemainder:      string = "Other Entries"
    ui_FileTypes:         string = "File Types"
    ui_SortTypes:         string = "Sort File Types"
    ui_Treemap:           string = "Treemap"
    ui_Sunburst:          string = "Sunburst"
    ui_Flame:             string = "Flame Graph"
    ui_Map:               string = "Space Map"
    ui_NameColumn:        string = "Name"
    ui_Size:              string = "Size"
    ui_Share:             string = "Share"
    ui_Files:             string = "Files"
    ui_Extension:         string = "Extension"
    ui_NoType:            string = "No Extension"
    ui_Empty:             string = "No measurable files in this view."
    ui_NoMatches:         string = "No files match the current filters."
    ui_Unknown:           string = "Unknown"
    ui_Shared:            string = "Shared"
    ui_Mount:             string = "Mounted Volume"
    ui_Link:              string = "Link"
    ui_Many:              string = "% Locations"
    ui_OpenFile:          string = "Open in Swag Scope"
    ui_RevealFailed:      string = "The file manager could not show this location."
    ui_Locate:            string = "Show in File Manager"
    ui_CopyPath:          string = "Copy Path"
}

private const French = #include("../../../datas/lang/fr/scope.diskusage.tweak")
private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded("lang/fr/scope.diskusage.tweak", French)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.diskusage")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, French), requireComplete: true)
}
