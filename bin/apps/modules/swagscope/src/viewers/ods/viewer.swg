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
        .addSelectors(".ods")
    }

    return result
}

private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide
    {
        return {}
    }

    let sheet = catch loadPreviewSheet(fileName) { return {} }
    return try Xlsx.renderThumbnail(ref sheet, maxSide)
}
