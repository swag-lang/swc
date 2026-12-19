#global public
#global namespace Viewer

using Gui, Pixel

// Creates a square command button showing `icon`, sized like every action of a command bar.
func createActionButton(parent: *Wnd, icon: ThemeIcons, flags = IconButtonFlags.None)->*IconButton
{
    let metrics = parent.themeMetrics()
    let size    = themeActionButtonSize(metrics)
    return IconButton.create(parent, parent.theme().icon(icon, themeActionIconSize(metrics)), Math.Rectangle{0, 0, size, size}, flags: flags | .IconOnly)
}

// Creates an icon-only button that opens a menu or a sheet: no arrow, the opened surface anchors to
// the button, which stays pressed while it is open.
func createActionMenuButton(parent: *Wnd, icon: ThemeIcons)->*IconButton
{
    let metrics = parent.themeMetrics()
    let size    = themeActionButtonSize(metrics)
    return IconButton.create(parent, parent.theme().icon(icon, themeActionIconSize(metrics)), Math.Rectangle{0, 0, size, size}, flags: .CenterContent | .IconOnly)
}

// Creates the menu part of a split command: `icon` repeats the action beside it, and the arrow says
// this part opens a menu of variants rather than acting.
func createActionDropDown(parent: *Wnd, icon: ThemeIcons)->*IconButton
{
    let metrics = parent.themeMetrics()
    let width   = themeDropDownButtonWidth(metrics)
    let height  = themeActionButtonSize(metrics)
    return IconButton.create(parent, parent.theme().icon(icon, themeActionIconSize(metrics)), Math.Rectangle{0, 0, width, height}, flags: .CenterContent | .IconOnly)
}

// Creates the button that opens the option sheet of a viewer: an icon alone, so no arrow.
func createOptionsButton(parent: *Wnd)->*IconButton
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
{
    let metrics     = parent.themeMetrics()
    with let result = IconButton.create(parent,
                                        parent.theme().icon(icon, themeRowIconSize(metrics)),
                                        Math.Rectangle{0, 0, ReadingCellSize, ReadingCellSize},
                                        flags: flags | .CenterContent | .IconOnly)
    {
        .dockStyle = .Left
        .maxSize.y = ReadingCellSize
        .setForm(.Rectangle)
    }

    return result
}

// Creates the cell of a command on the line of readings: the same quiet cell of [[ReadingCellSize]] as
// [[createReadingButton]], whose glyph, name and tooltip come from the command `id` once it is
// described, so that the cell carries no margin and no shape of its own.
func createReadingCommandButton(parent: *Wnd, id: WndId)->*IconButton
{
    with let result = IconButton.create(parent,
                                        {},
                                        Math.Rectangle{0, 0, ReadingCellSize, ReadingCellSize},
                                        id,
                                        flags: .IconOnly | .CenterContent)
    {
        .dockStyle = .Left
        .maxSize.y = ReadingCellSize
        .setForm(.Rectangle)
    }

    return result
}

// Creates the menu part of a split command on the line of readings: the glyph and the arrow that says
// it opens variants.
func createReadingDropDown(parent: *Wnd, icon: ThemeIcons)->*IconButton
{
    let metrics     = parent.themeMetrics()
    with let result = IconButton.create(parent,
                                        parent.theme().icon(icon, themeRowIconSize(metrics)),
                                        Math.Rectangle{0, 0, ReadingCellSize + 2 * metrics.btnIcon_SpacingArrowH, ReadingCellSize},
                                        flags: .CenterContent | .IconOnly)
    {
        .dockStyle = .Left
        .maxSize.y = ReadingCellSize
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
{
    with let result = createReadingButton(info, .Options)
    {
        .toolTip = appStrings().ui_Options
    }

    return result
}

// Writes `badge` beside the icon of an options button, or nothing when it is empty.
//
// A badge reports a setting the reader would want to see without opening the sheet, such as a
// playback rate that is not the normal one. The button widens to hold it.
func setOptionsBadge(button: *IconButton, badge: string)
{
    if button.name.text == badge
    {
        return
    }

    button.setText(badge)
    if badge.count
    {
        button.updateFlags(remove: .IconOnly)
    }
    else
    {
        button.updateFlags(.IconOnly)
    }

    let metrics = button.themeMetrics()
    var width   = themeActionButtonSize(metrics)
    if badge.count
    {
        width += Painter.measureString(badge, unwrap button.font().regular).width + metrics.btnIcon_SpacingTextH + 2
    }

    button.resize(Math.ceil(width), button.position.height)
    button.parent?.applyLayout()
}
