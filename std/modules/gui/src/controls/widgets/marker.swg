#global internal

using Core, Pixel

// The colors of a check box or a radio button: its marker at rest, its marker once chosen, and its
// caption.
struct MarkerInk
{
    rest:         Color     // Fill of the empty marker.
    restBorder:   Color     // Ring of the empty marker.
    chosen:       Color     // Fill of the chosen marker.
    chosenBorder: Color     // Ring of the chosen marker.
    mark:         Color     // Check, dash or dot.
    caption:      Color
}

// The theme images of a marker.
struct MarkerShape
{
    #[Swag.View]
    rest:         *const ThemeImageRect
    #[Swag.View]
    restBorder:   *const ThemeImageRect
    #[Swag.View]
    chosen:       *const ThemeImageRect
    #[Swag.View]
    chosenBorder: *const ThemeImageRect
    #[Swag.View]
    mark:         *const ThemeImageRect
    growth:       f32     // Share of the marker cell the mark gains on each side as it appears.
}

impl Button
{
    // Returns the ink of an empty marker and of its caption. The control adds its chosen look.
    mtd restingMarkerInk(disabled, chosen: bool)->MarkerInk
    {
        let colors = .themeColors()
        var result: #returntype = .forState!{MarkerInk}(disabled,
                                                        rest: {rest: colors.btnCheck_Bk, restBorder: colors.btnCheck_Border, caption: colors.btnCheck_Text},
                                                        hot: {rest: colors.btnCheck_HotBk, restBorder: colors.btnCheck_HotBorder, caption: colors.btnCheck_HotText},
                                                        pressed: {rest: colors.btnCheck_PressedBk, restBorder: colors.btnCheck_PressedBorder, caption: colors.btnCheck_PressedText},
                                                        unavailable: {rest: colors.btnCheck_DisabledBk, restBorder: colors.btnCheck_DisabledBorder, caption: colors.btnCheck_DisabledText})
        if chosen and not disabled
        {
            result.caption = colors.btnCheck_CheckedText
        }

        return result
    }

    // Draws the marker, its caption, and the focus ring around both.
    //
    // The chosen look is laid over the resting one at `presence`.
    mtd paintMarkerButton(bc: *PaintContext, shape: MarkerShape, ink: MarkerInk, presence: f32, rightAligned: bool)
        where ends any Painter
    {
        let theme      = .theme()
        let metrics    = .themeMetrics()
        let painter    = bc.painter
        let clientRect = .clientRect()
        let size       = metrics.btnCheck_Size
        let inset      = size * metrics.btnCheck_AtlasInsetRatio

        // The outline stands on the edge of the control, and the cell keeps the transparent margin
        // of the atlas around it. The cell is level with the wording, not with the box: a mark
        // centered on the box reads as sitting under the label it belongs to.
        let top     = .name.isEmpty() ? clientRect.vertCenter() - size * 0.5 : opticalTop(.font(), clientRect.vertCenter(), size)
        let cell    = Math.Rectangle{rightAligned ? clientRect.right() - size + inset : clientRect.x - inset, top, size, size}
        var outline = cell
        outline.inflate(-inset)
        if presence < 1
        {
            theme.drawSubRect(painter, cell, shape.rest, fadeColor(ink.rest, 1 - presence))
            theme.drawSubRect(painter, cell, shape.restBorder, fadeColor(ink.restBorder, 1 - presence))
        }

        // The mark grows into its marker as the marker fills.
        if presence > 0
        {
            var mark = cell
            mark.inflate(-size * shape.growth * (1 - presence))
            theme.drawSubRect(painter, cell, shape.chosen, fadeColor(ink.chosen, presence))
            theme.drawSubRect(painter, cell, shape.chosenBorder, fadeColor(ink.chosenBorder, presence))
            theme.drawSubRect(painter, mark, shape.mark, fadeColor(ink.mark, presence))
        }

        var caption = clientRect
        if rightAligned
        {
            caption.width -= .markerCaptionInset()
        }
        else
        {
            caption.moveLeft(.markerCaptionInset())
        }

        .paintCaption(painter, caption, .icon, ink.caption, rightAligned ? .Right : .Left)

        // The marker and the wording are one target, and the ring is drawn around that rather than
        // around the cell the layout gave the control. See [[Gui.Button.markerFocusRect]].
        if not bc.isDisabled and .showsFocusRing()
        {
            theme.drawFocusRing(painter, .markerFocusRect(outline))
        }
    }

    // Returns the room the outline of the marker and the air after it take beside the caption.
    mtd markerCaptionInset()->f32
    {
        let metrics = .themeMetrics()
        return metrics.btnCheck_Size * (1 - 2 * metrics.btnCheck_AtlasInsetRatio) + metrics.btnCheck_Padding
    }

    // Returns the room the marker, its padding, and the caption need.
    //
    // The caption keeps the same trailing margin it has leading room, so a marker followed by a long
    // label does not end flush against the edge of the control.
    mtd measureMarkerButton()->Math.Point
    {
        let metrics = .themeMetrics()
        let width   = metrics.btnCheck_Size + metrics.btnCheck_Padding + .captionWidth() + metrics.btnPush_TextMargin
        return {Math.max(width, metrics.btnPush_Width), metrics.btnPush_Height}
    }
}

// Creates a check box or a radio button. A zero extent takes the theme size, and a zero width then
// follows the caption, with the theme width as a floor.
func createMarkerButton!{T}(parent: *Wnd, name: string, position: Math.Rectangle, id: maybe WndId)->*T
    where result keeps parent
    where ends parent.children
{
    let metrics = parent.themeMetrics()
    var pos     = position
    pos.width  = position.width ? position.width : metrics.btnPush_Width
    pos.height = position.height ? position.height : metrics.btnPush_Height

    // The paint draws the focus ring around the marker and its wording rather than around the cell,
    // so the generic one is turned off.
    let result = Wnd.create!{T}(parent, name, pos, id)
    result.focusPolicy = .Tab
    result.wndFlags    |= .ActivatesOnKey | .NoFocusRing
    if position.width == 0
    {
        result.preferredSize.x = 0
    }

    return result
}

private const MarkerPresence = "Gui.Marker.Presence"

// Returns how much of the chosen look `button` shows now.
//
// A mark that no longer moves, such as one hidden on its way, is where the state puts it.
func shownMarkPresence!{T}(button: *T, chosen, disabled: bool)->f32
{
    if disabled
    {
        return chosen ? 1 : 0
    }

    if not button.app().animator.isActive(button, AnimationChannel.from(MarkerPresence))
    {
        button.markPresence = chosen ? 1 : 0
    }

    return button.markPresence
}

// Eases the chosen look of `button` in or out; a control nobody can see takes it at once.
func easeMarkPresence!{T}(button: *T, chosen: bool)
{
    button.invalidate()
    let destination = chosen ? 1_f32 : 0
    if not button.surface
    {
        button.markPresence = destination
        return
    }

    let channel  = AnimationChannel.from(MarkerPresence)
    let animator = ref button.app().animator
    if not button.isVisible() or button.app().isReducedMotion()
    {
        animator.cancel(button, channel)
        button.markPresence = destination
        return
    }

    var options: AnimationOptions
    options.duration = Time.Duration.fromSeconds(button.themeMetrics().motion_QuickSeconds)
    options.easing   = .EaseOut
    discard animator.animateF32(button, channel, button.markPresence, destination, func(target, value) { target.markPresence = value }, options)
}
