#global private

using Swag, Core, Pixel

// Updating a virtual list keeps the hovered row and removes out-of-range selection.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 260)
    let list = ListCtrl.createSimple(ref host.root, {0, 0, 280, 240})
    list.updateFlags(.HotTrack)
    list.onFillVirtualLine = func(_, line, index)
    {
        if line
        {
            discard line.setItem(0, Format.toString("row %", index).toString())
        }
    }

    list.setVirtualCount(4)
    host.root.applyLayout()
    host.moveMouse({40, list.lineHeight() * 1.5})
    host.finishAnimations()
    Swag.require(list.hotIndex == 1)
    list.selectLine(3)
    list.updateVirtualCount(6)
    list.updateVirtualCount(3)
    Swag.require(list.hotIndex == 1 and list.hotPresence == 1)
    Swag.require(list.selModel.isEmpty())
    list.updateVirtualCount(1)
    Swag.require(list.hotIndex == Swag.U32.Max)
}

// The ground of the row under the pointer comes in over a beat, and the one it left goes out.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 260)
    host.setReducedMotion(false)

    with let list = ListCtrl.createSimple(ref host.root, {0, 0, 280, 240})
    {
        .updateFlags(.HotTrack)
        for name in ["One", "Two", "Three"]
        {
            .createLine(name)
        }

        .computeLayout()
    }

    host.root.applyLayout()
    let row = list.lineHeight()
    host.moveMouse({40, row * 0.5})
    Swag.require(list.hotIndex == 0 and list.hotPresence < 1)
    host.finishAnimations()
    Swag.require(list.hotPresence == 1)

    host.moveMouse({40, row * 1.5})
    Swag.require(list.hotIndex == 1 and list.leftIndex == 0 and list.leftPresence == 1)
    host.finishAnimations()
    Swag.require(list.hotPresence == 1 and list.leftPresence == 0)
}

// Files and folders carry the quiet hues of their kinds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(100, 100)
    let theme  = host.root.theme()
    let colors = host.root.themeColors()
    Swag.require(theme.fileGlyph("photo.JPG", false).color == colors.fileKind_Image)
    Swag.require(theme.fileGlyph("film.mkv", false).color == colors.fileKind_Video)
    Swag.require(theme.fileGlyph("report.pdf", false).color == colors.fileKind_Document)
    Swag.require(theme.fileGlyph("notes.txt", false).color.a == 0)
    Swag.require(theme.fileGlyph("Captures", true).color == colors.fileKind_Folder)
    Swag.require(Theme.fileIcon("photo.JPG") == .FileImage and Theme.fileIcon("film.mkv") == .FileVideo)
    Swag.require(Theme.fileIcon("report.pdf") == .File and Theme.fileIcon("notes") == .File)

    // Direct requests must carry the same semantic tint in both palettes, without fileGlyph.
    for light in [false, true]
    {
        if light
        {
            host.theme.setLight()
        }
        else
        {
            host.theme.setDark()
        }

        Swag.require(theme.icon(.Folder).color == colors.fileKind_Folder)
        Swag.require(theme.icon(.FileImage).color == colors.fileKind_Image)
        Swag.require(theme.icon(.FileCode).color == colors.fileKind_Code)
        Swag.require(theme.icon(.FileAudio).color == colors.fileKind_Audio)
        Swag.require(theme.icon(.FileVideo).color == colors.fileKind_Video)
        Swag.require(theme.icon(.FileArchive).color == colors.fileKind_Archive)
        Swag.require(theme.icon(.File).color.a == 0 and theme.icon(.History).color.a == 0)
    }
}
