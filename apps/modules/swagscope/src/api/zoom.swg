#global public
#global namespace Viewer

using Core, Gui

// The text zoom every reading viewer offers, in percent: its range, and the notch a key or a
// wheel step moves it by.
const MinZoom  = 50_u32
const MaxZoom  = 300_u32
const ZoomStep = 25_u32

// The zoom button of an information group: its width, the air inside it on each side of its
// words, and the slot it takes in the group with the gap that parts it from the cell before it.
// The button stands flush against the end of the line, like the last cell of any row.
const ZoomButtonWidth   = 52.0
const ZoomButtonPadding = 3.0
const ZoomSlotWidth     = ZoomButtonWidth + 2.0

// Returns the label of a zoom level, as the information bar shows it.
func zoomText(percent: u32)->String => Format.toString("% %", percent, "%")

// Returns `percent` brought within the zoom range.
func clampZoom(percent: u32)->u32 => Math.clamp(percent, MinZoom, MaxZoom)

// Returns the zoom one notch above `percent`.
func zoomIn(percent: u32)->u32 => clampZoom(percent + ZoomStep)

// Returns the zoom one notch below `percent`, never under the range.
func zoomOut(percent: u32)->u32 => percent > MinZoom + ZoomStep ? percent - ZoomStep : MinZoom

// Creates the zoom readout a viewer shows in its information group `info`: a menu button that reads
// the level in use, `100 %` until the viewer sets one. The caller connects what pressing it does.
func createZoomButton(info: *Wnd, id, toolTip: string, width = ZoomButtonWidth)->*IconButton
    where result from nothing
    where ends info.children
{
    let button = IconButton.create(info, {}, Math.Rectangle{0, 0, width, ReadingCellSize}, id)
    configureZoomButton(button, toolTip)
    return button
}

// Applies the shared zoom button's appearance and keyboard behavior to specialized reader controls.
func configureZoomButton(button: *IconButton, toolTip: string, percent = 100_u32)
{
    with button
    {
        .dockStyle   = .Right
        .maxSize.y   = ReadingCellSize
        .margin      = {button.themeMetrics().action_Gap, 0, 0, 0}
        .padding     = {ZoomButtonPadding, .themeMetrics().action_Padding, ZoomButtonPadding, .themeMetrics().action_Padding}
        .focusPolicy = .Tab
        .wndFlags    |= .ActivatesOnKey | .FocusRing
        .toolTip     = toolTip
        .updateFlags(.CenterContent)
        .setText(zoomText(percent))
        .setArrowPosition(.RightUpward)
        .setForm(.Rectangle)
        .style.setFont(button.theme().createDefaultFontFs(11), .Regular)
    }
}

// Reports whether `key` is a zoom shortcut: Ctrl with plus or minus steps the zoom, Ctrl with 0
// resets it.
func isZoomKey(key: *const KeyEvent)->bool
{
    if key.kind != .Pressed or key.modifiers != .Control
    {
        return false
    }

    switch key.key
    {
    case .Add, .OemPlus, .Subtract, .OemMinus, .D0: return true
    default: return false
    }
}

// Reports whether `mouse` is a zoom gesture: the wheel turned with Ctrl alone, the chord the zoom
// keys take. Any other modifier leaves the wheel to the view, which scrolls across under Shift.
func isZoomWheel(mouse: *const MouseEvent)->bool => mouse.kind == .Wheel and mouse.modifiers == .Control

// Returns the zoom the wheel gesture `mouse` asks for from `percent`: one notch in when the wheel
// turns away from the reader, one notch out when it turns towards them.
func zoomAfterWheel(mouse: *const MouseEvent, percent: u32)->u32
{
    if mouse.delta.y > 0
    {
        return zoomIn(percent)
    }

    if mouse.delta.y < 0
    {
        return zoomOut(percent)
    }

    return percent
}

// Returns the zoom the shortcut `key` asks for from `percent`.
func zoomAfterKey(key: *const KeyEvent, percent: u32)->u32
{
    switch key.key
    {
    case .Add, .OemPlus:       return zoomIn(percent)
    case .Subtract, .OemMinus: return zoomOut(percent)
    default: return 100
    }
}

// Returns the requested text size for a key or wheel gesture, or zero to leave the event to the reader.
func requestedZoom(evt: IEvent, current: u32)->u32
{
    switch evt
    {
    case KeyEvent as key where isZoomKey(key):         return zoomAfterKey(key, current)
    case MouseEvent as mouse where isZoomWheel(mouse): return zoomAfterWheel(mouse, current)
    default: return 0
    }
}

// One level of the zoom menu: its percentage, and its label.
private struct ZoomPreset
{
    percent: u32
    label:   string
}

// Text is read near its own size, so the levels stay around 100 % and inside the text zoom range.
// A picture or a score can be far wider than the window and offers levels down to 25 % instead,
// and a PDF page, read like text, keeps the levels near its actual size.
private const ZoomPresets: [5] ZoomPreset = [
    ZoomPreset{75, "75 %"},
    ZoomPreset{100, "100 %"},
    ZoomPreset{125, "125 %"},
    ZoomPreset{150, "150 %"},
    ZoomPreset{200, "200 %"}]

// Shows the zoom menu of a reading viewer beside `anchor`, with the level in use checked, and
// returns the level the reader picked, or 0 when the menu closed without a choice.
func pickZoom(owner: *Wnd, anchor: *IconButton, current: u32)->u32
    where ends any SurfaceWnd.children
    where ends any Wnd
{
    return zoomChoice(createZoomMenu(owner, current).doModal(anchor, autoDestroy: true, dispatchCommand: false))
}

// Shows the same zoom menu at the surface point `at`, placed around it as `pos` says: where the
// lens stood, for a viewer whose window shows no zoom control to open it beside.
func pickZoom(owner: *Wnd, at: Math.Point, pos: PopupPosition, current: u32)->u32
    where ends any SurfaceWnd.children
    where ends any Wnd
{
    return zoomChoice(createZoomMenu(owner, current).doModal(at, pos, autoDestroy: true, dispatchCommand: false))
}

// Posts the selected percentage to the same named command used by the lens.
internal func showZoomChoices(owner: *Wnd, anchor: *IconButton, current: u32, id: WndId, option = "percent")
    where ends any SurfaceWnd.children
    where ends any Wnd
{
    let menu = MenuCtrl.createPopup(owner, owner: owner)
    for preset in ZoomPresets
    {
        let argument = Format.toString("%: %", option, preset.percent)
        menu.addItem(preset.label, id, checked: preset.percent == current).setArguments([argument.toString()])
    }

    discard menu.doModal(anchor, autoDestroy: true)
}

private struct ZoomOptions
{
    #[CommandLine.ArgParams(help: "Zoom, in whole percent.")]
    percent: u32
}

internal func sendZoomCommand(owner: *Wnd, id: WndId, percent: u32)
{
    owner.sendCommand!{ZoomOptions}(id, {percent: percent})
}

internal func describeZoomPresets!{T}(entries: *LensEntries, id: WndId, current: u32, view: *T, apply: func(*T, u32))
    where entries.invoke keeps view
{
    entries.addArgumentCommand(id,
                               appStrings().cmd_ZoomMenu,
                               .ZoomLevels,
                               func|view, apply|(arguments)
                               {
                                   var options: ZoomOptions
                                   discard catch Commands.parse(ref options, arguments)
                                   {
                                       return
                                   }
                                   if options.percent >= MinZoom and options.percent <= MaxZoom
                                   {
                                       apply(view, options.percent)
                                   }
                               },
                               list: false,
                               argumentHelp: "Use percent: with a whole-number zoom percentage.",
                               argumentType: ZoomOptions)
    if entries.prefix == .Line or (entries.query.isEmpty() and entries.prefix == .None)
    {
        return
    }

    for preset in ZoomPresets
    {
        let option = Format.toString("percent: %", preset.percent)
        entries.addInvocation(id, [option.toString()], preset.label, .ZoomLevels, checked: current == preset.percent)
    }
}

private func createZoomMenu(owner: *Wnd, current: u32)->*MenuCtrl
{
    let menu = MenuCtrl.createPopup(owner, owner: owner)
    for preset in ZoomPresets
    {
        menu.addItem(preset.label, Format.toString("%", preset.percent), checked: preset.percent == current)
    }

    return menu
}

private func zoomChoice(chosen: maybe WndId)->u32
{
    for preset in ZoomPresets where chosen == Format.toString("%", preset.percent)
    {
        return preset.percent
    }

    return 0
}
