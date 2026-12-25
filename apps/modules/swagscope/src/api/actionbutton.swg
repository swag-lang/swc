#global public
#global namespace Viewer

using Gui, Pixel, Core

// Creates a square command button showing `icon`, sized like every action of a command bar.
func createActionButton(parent: *Wnd, icon: ThemeIcons, flags = IconButtonFlags.None)->*IconButton
    where ends parent.children
{
    let metrics     = parent.themeMetrics()
    let size        = themeActionButtonSize(metrics)
    with let result = IconButton.create(parent, parent.theme().icon(icon, themeActionIconSize(metrics)), Math.Rectangle{0, 0, size, size}, flags: flags | .IconOnly)
    {
        .padding = metrics.action_Padding
    }

    return result
}

// Creates an icon-only button that opens a menu or a sheet: no arrow, the opened surface anchors to
// the button, which stays pressed while it is open.
func createActionMenuButton(parent: *Wnd, icon: ThemeIcons)->*IconButton
    where ends parent.children
{
    let metrics     = parent.themeMetrics()
    let size        = themeActionButtonSize(metrics)
    with let result = IconButton.create(parent, parent.theme().icon(icon, themeActionIconSize(metrics)), Math.Rectangle{0, 0, size, size}, flags: .CenterContent | .IconOnly)
    {
        .padding = metrics.action_Padding
    }

    return result
}

// Creates the button that opens the option sheet of a viewer: an icon alone, so no arrow.
func createOptionsButton(parent: *Wnd)->*IconButton
    where ends parent.children
{
    with let result = createActionMenuButton(parent, .Options)
    {
        .toolTip = appStrings().ui_Options
        .setTextPosition(.Right)
    }

    return result
}

// Width the options button of the line of readings takes beside the zoom: a reading cell.
const InfoOptionsWidth = ReadingCellSize

// Creates a button of the line of readings: a quiet cell of [[ReadingCellSize]] holding a glyph of the
// row size. The line of readings keeps its icons smaller than a command bar does.
func createReadingButton(parent: *Wnd, icon: ThemeIcons, flags = IconButtonFlags.None)->*IconButton
    where ends parent.children
{
    let metrics     = parent.themeMetrics()
    with let result = IconButton.create(parent,
                                        parent.theme().icon(icon, themeRowIconSize(metrics)),
                                        Math.Rectangle{0, 0, ReadingCellSize, ReadingCellSize},
                                        flags: flags | .CenterContent | .IconOnly)
    {
        .dockStyle = .Left
        .maxSize.y = ReadingCellSize
        .padding   = metrics.action_Padding
        .setForm(.Rectangle)
    }

    return result
}

// Creates the cell of a command on the line of readings: the same quiet cell of [[ReadingCellSize]] as
// [[createReadingButton]], whose glyph, name and tooltip come from the command `id` once it is
// described, so that the cell carries no margin and no shape of its own.
func createReadingCommandButton(parent: *Wnd, id: WndId)->*IconButton
    where result from nothing
    where ends parent.children
{
    let metrics     = parent.themeMetrics()
    with let result = IconButton.create(parent,
                                        {},
                                        Math.Rectangle{0, 0, ReadingCellSize, ReadingCellSize},
                                        id,
                                        flags: .IconOnly | .CenterContent)
    {
        .dockStyle = .Left
        .maxSize.y = ReadingCellSize
        .padding   = metrics.action_Padding
        .setForm(.Rectangle)
    }

    return result
}

// Creates the menu part of a split command on the line of readings: the glyph and the arrow that says
// it opens variants.
func createReadingDropDown(parent: *Wnd, icon: ThemeIcons)->*IconButton
    where ends parent.children
{
    let metrics     = parent.themeMetrics()
    with let result = IconButton.create(parent,
                                        parent.theme().icon(icon, themeRowIconSize(metrics)),
                                        Math.Rectangle{0, 0, ReadingCellSize + 2 * metrics.btnIcon_SpacingArrowH, ReadingCellSize},
                                        flags: .CenterContent | .IconOnly)
    {
        .dockStyle = .Left
        .maxSize.y = ReadingCellSize
        .padding   = metrics.action_Padding
        .setForm(.Rectangle)
    }

    return result
}

// Creates the options button of a viewer whose options are its only command, on the line of
// readings at the foot of the document, before the zoom.
//
// Such a viewer has nothing to float over its document: a lone button standing in the middle of
// the foot would be a toolbar of one. On the line of readings it is a quiet glyph like the zoom
// beside it. The glyph is alone, so it carries no arrow; the zoom keeps its own, as a value. A viewer with real commands keeps its
// options among them, in its command group.
func createInfoOptionsButton(info: *Wnd)->*IconButton
    where ends info.children
{
    with let result = createReadingButton(info, .Options)
    {
        .toolTip = appStrings().ui_Options
    }

    return result
}
