#global internal
#global namespace Viewers.Ods

using Core, Gui, Pixel

func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "ods"
        .staticName   = "OpenDocument Spreadsheet"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Ods)
        .create       = func(host) { Xlsx.createWorkbookViewer(host, ref load) }
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "ods/sample.ods"
        .addSelectors(".ods;.ots")
    }

    return result
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    return try Xlsx.renderWorkbookThumbnail(fileName, maxSide, colors, func(path)->Xlsx.Workbook fail => try load(path))
}
