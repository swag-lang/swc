#global public

using Core, Pixel

// Configures linear-slider behavior and presentation.
#[Swag.EnumFlags]
enum SliderFlags
{
    None = 0       // No flags are enabled.
    Range          // Displays independent lower and upper thumbs.
    HilightBar     // Highlights the selected portion of the track.
    Vertical       // Lays out the track from top to bottom.
    Integer        // Snaps values to integers when no explicit step is configured.
    ShowSteps      // Draws explicit step markers when a step is configured.
}

// Provides a linear single-value or range slider.
struct Slider
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        flags = SliderFlags.HilightBar     // Active behavior and presentation flags.
        sigStartChange: SigArray!{func||(*Wnd)}     // Emitted when a user-style change transaction starts.
        sigChanged:     SigArray!{func||(*Wnd)}     // Emitted after either value changes.
        sigEndChange:   SigArray!{func||(*Wnd)}     // Emitted when a user-style change transaction ends.
    }

    using range: ValueRange     // Values, bounds and step.

    // Drag and hover state of the two markers, and the color animations that follow it. The
    // mouse and keyboard events maintain all of it; connect to the signals to react to a change.
    isMoving:       bool     // Whether a drag gesture is in progress.
    isLowerPressed: bool     // Whether the first marker is held down.
    isUpperPressed: bool     // Whether the second marker is held down.
    isLowerHot:     bool     // Whether the mouse is over the first marker.
    isUpperHot:     bool     // Whether the mouse is over the second marker.
    grabOffset:     f32      // Grab offset inside the marker, kept for the drag.

    lowerMarkerAnimation: BlendColor     // Color animation of the first marker.
    upperMarkerAnimation: BlendColor     // Color animation of the second marker.
    lowerStepAnimation:   BlendColor     // Color animation of the first step indicator.
    upperStepAnimation:   BlendColor     // Color animation of the second step indicator.
}

impl IWnd for Slider
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc      = evt.paintContext
        let theme   = .theme()
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let rects   = .themeRects()

        let isRange   = .flags.has(.Range)
        let highlight = .flags.has(.HilightBar)

        var colorBkLeft:   Color
        var colorBkMiddle: Color
        var colorBkRight:  Color
        var colorMark1:    Color
        var colorMark2:    Color

        if bc.isDisabled
        {
            colorBkLeft   = colors.slider_DisabledBk
            colorBkMiddle = colors.slider_DisabledBk
            colorBkRight  = colors.slider_DisabledBk
            if highlight and isRange
            {
                colorBkMiddle = colors.slider_DisabledHilightBk
            }
            else if highlight
            {
                colorBkLeft = colors.slider_DisabledHilightBk
            }

            colorMark1 = colors.slider_DisabledMark
            colorMark2 = colors.slider_DisabledMark
        }
        else
        {
            colorBkLeft   = highlight and not isRange ? colors.slider_HilightBk : colors.slider_BkLeft
            colorBkMiddle = highlight and isRange ? colors.slider_HilightBk : colors.slider_BkMiddle
            colorBkRight  = colors.slider_BkRight
            colorMark1    = .markerColor(.isLowerPressed, .isLowerHot)
            colorMark2    = .markerColor(.isUpperPressed, .isUpperHot)
        }

        // Pos box
        let posBox1 = .firstThumbRect()
        let posBox2 = .secondThumbRect()

        let isVertical = .flags.has(.Vertical)
        let trackRect  = .trackRect()

        // Bar left
        var left = trackRect
        if isVertical
        {
            left.height = (trackRect.height * .lowerRatio)
            theme.drawSubRect(bc.painter, left, ref rects.slider_BkLeftVert, colorBkLeft)
        }
        else
        {
            left.width = (trackRect.width * .lowerRatio)
            theme.drawSubRect(bc.painter, left, ref rects.slider_BkLeft, colorBkLeft)
        }

        // Bar right
        let valueRight = isRange ? .upperRatio : .lowerRatio
        var right      = trackRect
        if isVertical
        {
            right.y      += (trackRect.height * valueRight)
            right.height -= (trackRect.height * valueRight)
            theme.drawSubRect(bc.painter, right, ref rects.slider_BkRightVert, colorBkRight)
        }
        else
        {
            right.x     += (trackRect.width * valueRight)
            right.width -= (trackRect.width * valueRight)
            theme.drawSubRect(bc.painter, right, ref rects.slider_BkRight, colorBkRight)
        }

        // Bar middle
        if isRange
        {
            var middle = trackRect
            if isVertical
            {
                middle.y = left.bottom()
                middle.setBottom(right.y)
                theme.drawSubRect(bc.painter, middle, ref rects.slider_BkMiddleVert, colorBkMiddle)
            }
            else
            {
                middle.x = left.right()
                middle.setRight(right.x)
                theme.drawSubRect(bc.painter, middle, ref rects.slider_BkMiddle, colorBkMiddle)
            }
        }

        // Display steps
        if .steps > 0 and .flags.has(.ShowSteps)
        {
            if .isLowerHot or .isUpperHot or .isMoving
            {
                .lowerStepAnimation.apply(me, colors.slider_HotStepBk)
                .upperStepAnimation.apply(me, colors.slider_HotStepBk)
            }
            else
            {
                .lowerStepAnimation.apply(me, colors.slider_StepBk)
                .upperStepAnimation.apply(me, colors.slider_HilightStepBk)
            }

            // Every step inside the bounds, the last one included however its ratio rounds.
            let lastStep = cast(u32, 1 / .steps + 0.001)
            for i in 0 to lastStep
            {
                let x       = i * .steps
                let posStep = .thumbRectAt(x, metrics.slider_StepSize)

                let isFilled = x <= .lowerRatio or (isRange and x <= .upperRatio)
                let color    = highlight and isFilled ? .upperStepAnimation.cur() : .lowerStepAnimation.cur()
                theme.drawSubRect(bc.painter, posStep, ref rects.slider_Step, color)
            }
        }

        // The knobs are white in both themes, so each keeps a hairline ring that separates it from
        // a light ground.
        .lowerMarkerAnimation.apply(me, colorMark1)
        theme.drawSubRect(bc.painter, posBox1, ref rects.slider_Mark, .lowerMarkerAnimation.cur())
        theme.drawSubRect(bc.painter, posBox1, ref rects.slider_MarkBorder, colors.slider_MarkBorder)

        if isRange
        {
            .upperMarkerAnimation.apply(me, colorMark2)
            theme.drawSubRect(bc.painter, posBox2, ref rects.slider_Mark, .upperMarkerAnimation.cur())
            theme.drawSubRect(bc.painter, posBox2, ref rects.slider_MarkBorder, colors.slider_MarkBorder)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos = .surfaceToLocal(evt.surfacePos)

        switch evt.kind
        {
        case .Wheel:
            evt.accepted = false
            return

        case .Leave:
            .isLowerHot, .isUpperHot = false
            .invalidate()

        case .Move:
            if not .isMoving
            {
                .hitTest(evt.surfacePos)
                break
            }

            let ratio = .trackRatioAt(pos)
            if .isLowerPressed
            {
                .setLowerRatio(ratio)
            }
            else if .isUpperPressed
            {
                .setUpperRatio(ratio)
            }

            .invalidate()

        case .Pressed:
            if evt.button == .Left
            {
                .press(pos)
            }

        case .Released:
            if .isMoving and evt.button == .Left
            {
                .releaseMouse()
                .isLowerPressed, .isUpperPressed, .isMoving = false
                .hitTest(evt.surfacePos)
                .invalidate()
                .endChange()
            }

        default:
            break
        }
    }

    // Keyboard control of the focused slider. Left/Down decrease and Right/Up
    // increase the (left) value by one step; Home/End jump to min/max; Page keys
    // move by a larger amount. The step is the configured step, one integer unit
    // for an integer slider, or 5% of the range otherwise.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        let bigBy = Math.max(.keyStep() * 5, 0.1)

        switch evt.key
        {
        case .Left, .Down: .stepBy(-1)
        case .Right, .Up:  .stepBy(1)
        case .PageDown:    .stepActiveValue(-bigBy)
        case .PageUp:      .stepActiveValue(bigBy)
        case .Home:        .setActiveRatio(0)
        case .End:         .setActiveRatio(1)
        default:           return
        }

        evt.accepted = true
    }
}

private impl Slider
{
    // Returns the color of a marker in its current interaction state.
    mtd markerColor(pressed, hot: bool)->Color
    {
        let colors = .themeColors()
        if pressed
        {
            return colors.slider_PressedMark
        }

        return hot ? colors.slider_HotMark : colors.slider_Mark
    }

    // Returns the track ratio under `pos`, less the offset at which the marker was grabbed.
    //
    // A control too small to hold a track reads as its start.
    mtd trackRatioAt(pos: Math.Point)->f32
    {
        let rect   = .offsetClientRect()
        let extent = .flags.has(.Vertical) ? rect.height : rect.width
        if extent <= 0
        {
            return 0
        }

        let distance = .flags.has(.Vertical) ? pos.y - rect.y : pos.x - rect.x
        return (distance - .grabOffset) / extent
    }

    // Returns the distance along the track from the center of a marker to `pos`.
    mtd distanceFromCenter(pos: Math.Point, marker: Math.Rectangle)->f32
    {
        return .flags.has(.Vertical) ? pos.y - marker.vertCenter() : pos.x - marker.horzCenter()
    }

    // Starts a drag: grabs the marker under the pointer, or jumps the nearest one to it.
    mtd press(pos: Math.Point)
    {
        .isMoving = true
        .startChange()
        if .isLowerHot
        {
            .isLowerPressed = true
            .grabOffset     = .distanceFromCenter(pos, .firstThumbRect())
        }
        else if .isUpperHot
        {
            .isUpperPressed = true
            .grabOffset     = .distanceFromCenter(pos, .secondThumbRect())
        }
        else
        {
            .grabOffset = 0
            let ratio = .trackRatioAt(pos)
            if .flags.has(.Range) and ratio > (.lowerRatio + .upperRatio) * 0.5
            {
                .isUpperPressed = true
                .setUpperRatio(ratio)
            }
            else
            {
                .isLowerPressed = true
                .setLowerRatio(ratio)
            }
        }

        .captureMouse()
        .invalidate()
    }

    // Normalized step used by keyboard control: the configured step, one integer
    // unit, or 5% of the range as a fallback.
    mtd keyStep()->f32
    {
        if .steps > 0
        {
            return .steps
        }

        if .flags.has(.Integer) and .max > .min
        {
            return 1.0 / (.max - .min)
        }

        return 0.05
    }

    // Adjusts the active value by a normalized delta. For a range slider the right
    // mark is moved, mirroring the convention that the rightmost mark is the one a
    // user most often tweaks; otherwise the single value is moved.
    mtd stepActiveValue(delta: f32)
    {
        .startChange()
        if .flags.has(.Range)
        {
            .setUpperRatio(.upperRatio + delta)
        }
        else
        {
            .setLowerRatio(.lowerRatio + delta)
        }

        .endChange()
    }

    // Maps a normalized track position to the active value and optionally notifies listeners.
    mtd setActiveRatio(f: f32)
    {
        .startChange()
        if .flags.has(.Range)
        {
            .setUpperRatio(f)
        }
        else
        {
            .setLowerRatio(f)
        }

        .endChange()
    }

    mtd setLowerRatio(f: f32)
    {
        if .storeLower(f, .flags.has(.Range), .flags.has(.Integer))
        {
            .sigChanged.call(me)
            .invalidate()
        }
    }

    mtd setUpperRatio(f: f32)
    {
        if .storeUpper(f, .flags.has(.Range), .flags.has(.Integer))
        {
            .sigChanged.call(me)
            .invalidate()
        }
    }

    mtd hitTest(surfacePos: Math.Point)
    {
        let pos = .surfaceToLocal(surfacePos)
        if .isLowerHot or .isUpperHot
        {
            .invalidate()
            .isLowerHot, .isUpperHot = false
        }

        if .flags.has(.Range) and not .isUpperBlocked()
        {
            let rect = .secondThumbRect()
            if rect.contains(pos)
            {
                .isUpperHot = true
                .invalidate()
                return
            }
        }

        let rect = .firstThumbRect()
        if rect.contains(pos)
        {
            .isLowerHot = true
            .invalidate()
        }
    }

    mtd offsetClientRect()->Math.Rectangle
    {
        var result: #returntype = .clientRect()
        let boxSize = .themeMetrics().slider_BoxSize

        if .flags.has(.Vertical)
        {
            result.y      += (boxSize * 0.5)
            result.height -= boxSize
        }
        else
        {
            result.x     += (boxSize * 0.5)
            result.width -= boxSize
        }

        return result
    }

    mtd trackRect()->Math.Rectangle
    {
        var result: #returntype = .offsetClientRect()
        let trackSize = .themeMetrics().slider_TrackSize

        if .flags.has(.Vertical)
        {
            result.x     = result.horzCenter() - (trackSize * 0.5)
            result.width = trackSize
        }
        else
        {
            result.y      = result.vertCenter() - (trackSize * 0.5)
            result.height = trackSize
        }

        return result
    }

    mtd thumbRectAt(val, size: f32)->Math.Rectangle
    {
        var result: #returntype = .offsetClientRect()

        if .flags.has(.Vertical)
        {
            result.y += result.height * val
            result.y -= (size * 0.5)
            result.x = result.horzCenter() - (size * 0.5)
        }
        else
        {
            result.x += result.width * val
            result.x -= (size * 0.5)
            result.y = result.vertCenter() - (size * 0.5)
        }

        result.width, result.height = size
        return result
    }

    mtd firstThumbRect()->Math.Rectangle => .thumbRectAt(.lowerRatio, .themeMetrics().slider_BoxSize)

    mtd secondThumbRect()->Math.Rectangle => .thumbRectAt(.upperRatio, .themeMetrics().slider_BoxSize)

    mtd startChange()
    {
        .sigStartChange.call(me)
    }

    mtd endChange()
    {
        .sigEndChange.call(me)
    }
}

impl Slider
{
    // Moves the active value by one keyboard step, up when `dir` is positive and down otherwise.
    //
    // A range slider moves its upper value. The move is one start/change/end transaction, so a
    // host such as the property grid can drive the slider from its own key handling.
    mtd stepBy(dir: s32)
    {
        let s = .keyStep()
        .stepActiveValue(dir > 0 ? s : -s)
    }

    // Returns the single value, or the lower value in range mode.
    mtd const value()->f32 => .lowerValue()

    // Returns the lower value in configured value-space units.
    mtd const lowerValue()->f32 => .readAt(.lowerRatio, .flags.has(.Integer))

    // Returns the upper value in configured value-space units.
    mtd const upperValue()->f32 => .readAt(.upperRatio, .flags.has(.Integer))

    // Returns the inclusive minimum accepted by the slider.
    mtd const minimum()->f32 => .min

    // Returns the inclusive maximum accepted by the slider.
    mtd const maximum()->f32 => .max

    // Returns the configured value-space step, or zero for continuous values.
    mtd const step()->f32 => .steps * (.max - .min)

    // Sets the single value, emitting start/change/end signals as one transaction.
    mtd setValue(f: f32)
    {
        .setLowerValue(f)
    }

    // Sets the single value without emitting start/end transaction signals.
    //
    // [[Gui.Slider.sigChanged]] is still emitted when the effective value changes.
    mtd setValueWithoutGesture(f: f32)
    {
        .setLowerRatio(.ratioOf(f))
    }

    // Sets the lower value and emits one start/change/end transaction.
    mtd setLowerValue(f: f32)
    {
        .startChange()
        .setValueWithoutGesture(f)
        .endChange()
    }

    // Sets the upper value and emits one start/change/end transaction.
    mtd setUpperValue(f: f32)
    {
        .startChange()
        .setUpperRatio(.ratioOf(f))
        .endChange()
    }

    // Configures inclusive bounds and an optional value-space step.
    //
    // `steps` may span the complete range, which creates a two-value control at the bounds. The
    // current values keep their relative positions on the track, so configure the bounds before
    // setting values.
    mtd setBounds(min, max: f32, steps: f32 = 0)
    {
        .storeBounds(min, max, steps)
        .invalidate()
    }

    // Sets both range endpoints and emits at most one change notification.
    mtd setRange(lower, upper: f32)
    {
        Swag.assert(.flags.has(.Range))
        if .storeBoth(lower, upper, .flags.has(.Integer))
        {
            .startChange()
            .sigChanged.call(me)
            .invalidate()
            .endChange()
        }
    }

    // Creates a horizontal slider, optionally configured for ranges or vertical layout.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null, range = false, vertical = false)->*Slider
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        var pos = position

        if pos.height == 0
        {
            if vertical
            {
                pos.height = parent.themeMetrics().slider_Width
            }
            else
            {
                pos.height = parent.themeMetrics().slider_Height
            }
        }

        if pos.width == 0
        {
            if vertical
            {
                pos.width = parent.themeMetrics().slider_Height
            }
            else
            {
                pos.width = parent.themeMetrics().slider_Width
            }
        }

        let res = Wnd.create!{Slider}(parent, null, pos, id)
        res.focusPolicy = .Tab
        res.wndFlags    |= .FocusRing
        if range
        {
            res.flags.add(.Range)
        }

        if vertical
        {
            res.flags.add(.Vertical)
        }

        return res
    }
}
