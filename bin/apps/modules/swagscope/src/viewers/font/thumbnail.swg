#global internal
#global namespace Viewers.Typeface

using Core, Gui, Pixel

private const FontByteLimit = 32 * 1024 * 1024_u64

func loadThumbnail(fileName: string, side: u32)->Image fail
{
    var colors: ThemeColors
    colors.setLight()
    return try renderThumbnail(fileName, side, ref colors)
}

func renderThumbnail(fileName: string, side: u32, colors: *const ThemeColors)->Image fail
{
    if not side or Swag.isCancelled() or (try File.info(fileName)).size > FontByteLimit
    {
        return {}
    }

    var content = catch loadViewerContent(fileName, snapshot: true) { return {} }
    // Keep this source alive while the viewer takes its own reference to it.
    let source = content.source
    return try TypeFace.renderImage(ref source, content.faceIndices[content.selectedFaceIndex],
                                    func|side, colors, ref content|(face)->Image fail
    {
        content.typeFace = face
        return try renderViewerThumbnail(side, colors, func|ref content|(root)
        {
            discard createFontDocument(root, ref content)
        })
    })
}
