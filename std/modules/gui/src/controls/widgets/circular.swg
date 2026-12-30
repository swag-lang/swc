#global public

using Core, Pixel

// Configures circular-slider value behavior.
#[Swag.EnumFlags]
enum CircularFlags
{
    None = 0     // No flags are enabled.
    Range        // Displays independent lower and upper markers.
    Integer      // Snaps values to integers when no explicit step is configured.
}

// Selects how discrete positions are drawn around the track.
enum CircularStepForm
{
    None = 0     // Draws no step indicators.
    Dot          // Draws a dot at each indicated position.
    Tick         // Draws a radial tick at each indicated position.
}

// Selects how current values are marked on the track.
enum CircularMarkerForm
{
    None = 0     // Draws no value markers.
    Circle       // Draws a circular thumb centered on the track.
    Needle       // Draws a radial needle from the center.
}

// Provides a circular single-value or range slider.
struct Circular
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        flags:      CircularFlags     // Active value-behavior flags.
        stepForm:   CircularStepForm   = .Tick       // Visual form of the step indicators.
        markerForm: CircularMarkerForm = .Circle     // Visual form of the value markers.

        startAngle: f32 = 0     // Angle of the minimum value, in radians clockwise from the top.
        endAngle:   f32 = Math.ConstF32.TwoPi     // Angle of the maximum value, in radians clockwise from the top.

        tickCount:             u32 = 20     // Number of step indicators drawn around the track.
        tickInnerRadiusFactor: f32 = 2      // Distance from the track to the inner end of a step indicator, in logical units.
        tickOuterRadiusFactor: f32 = 6      // Distance from the track to the outer end of a step indicator, in logical units.
        circleGap:             f32 = 0      // Gap between two concentric track circles; zero draws a single circle.
        rangeColor:            Color        // Explicit range-arc color, or transparent for the theme color.

        sigStartChange: SigArray!{func||(*Wnd)}     // Emitted when a user-style change transaction starts.
        sigChanged:     SigArray!{func||(*Wnd)}     // Emitted after either value changes.
        sigEndChange:   SigArray!{func||(*Wnd)}     // Emitted when a user-style change transaction ends.
    }

    using range: ValueRange     // Values, bounds and step.

    // Drag and hover state of the two markers. The mouse events maintain all of it.
    isMoving:       bool     // Whether a drag gesture is in progress.
    isLowerPressed: bool     // Whether the first marker is held down.
    isUpperPressed: bool     // Whether the second marker is held down.
    isLowerHot:     bool     // Whether the mouse is over the first marker.
    isUpperHot:     bool     // Whether the mouse is over the second marker.

    // Track geometry, computed by `updateGeometry`.
    radius:  f32     // Radius of the main circular track.
    centerX: f32     // X coordinate of the track center.
    centerY: f32     // Y coordinate of the track center.

    lowerMarkerAnimation: BlendColor     // Color animation of the first marker.
    upperMarkerAnimation: BlendColor     // Color animation of the second marker.
    aniStep: BlendColor     // Color animation of the step indicators.
}

impl IWnd for Circular
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc     = evt.paintContext
        let colors = .themeColors()

        var colorBk:     Color
        var colorCircle: Color
        var colorMark1:  Color
        var colorMark2:  Color
        var colorStep:   Color

        if bc.isDisabled
        {
            colorBk     = colors.circular_DisabledBk
            colorCircle = colors.circular_DisabledCircle
            colorMark1  = colors.circular_DisabledMark
            colorMark2  = colors.circular_DisabledMark
            colorStep   = colors.circular_DisabledStep
        }
        else
        {
            colorBk     = colors.circular_Bk
            colorCircle = colors.circular_Circle
            colorStep   = colors.circular_Step
            colorMark1  = .markerColor(.isLowerPressed, .isLowerHot)
            colorMark2  = .markerColor(.isUpperPressed, .isUpperHot)
        }

        .updateGeometry()

        bc.painter.setAntialiased(true)
        if colorBk.a
        {
            bc.painter.fillCircle(.centerX, .centerY, .radius, Brush.createSolid(colorBk))
        }

        if .flags.has(.Range)
        {
            .drawRangeArc(bc.painter)
        }

        .drawCircularTrack(bc.painter, colorCircle)

        if .stepForm != .None and .tickCount > 0
        {
            .drawSteps(bc.painter, colorStep)
        }

        .lowerMarkerAnimation.apply(me, colorMark1)
        .drawValueMarker(bc.painter, .lowerMarkerAnimation.cur(), .lowerRatio)

        if .flags.has(.Range)
        {
            .upperMarkerAnimation.apply(me, colorMark2)
            .drawValueMarker(bc.painter, .upperMarkerAnimation.cur(), .upperRatio)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos = .surfaceToLocal(evt.surfacePos)
        .updateGeometry()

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

            let ratio = .angleToValue(.angleAt(pos))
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
}

private impl Circular
{
    // Returns the color of a marker in its current interaction state.
    mtd markerColor(pressed, hot: bool)->Color
    {
        let colors = .themeColors()
        if pressed
        {
            return colors.circular_PressedMark
        }

        return hot ? colors.circular_HotMark : colors.circular_Mark
    }

    // Starts a drag: holds the marker under the pointer, or jumps the nearest one to it.
    mtd press(pos: Math.Point)
    {
        .isMoving = true
        .startChange()
        if .isLowerHot
        {
            .isLowerPressed = true
        }
        else if .isUpperHot
        {
            .isUpperPressed = true
        }
        else
        {
            let ratio = .angleToValue(.angleAt(pos))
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

    internal mtd updateGeometry()
    {
        let clientRect = .clientRect()
        .centerX = clientRect.x + clientRect.width * 0.5
        .centerY = clientRect.y + clientRect.height * 0.5
        .radius  = Math.min(clientRect.width, clientRect.height) * 0.5
        .radius  -= 2
        if .tickOuterRadiusFactor > 0
        {
            .radius -= .tickOuterRadiusFactor
        }
    }

    mtd angleToValue(angle: f32)->f32
    {
        let totalAngle = .endAngle - .startAngle

        // An angle outside a partial arc belongs to the closest end of the arc.
        if angle > totalAngle
        {
            let distanceToEnd   = angle - totalAngle
            let distanceToStart = Math.ConstF32.TwoPi - angle
            return distanceToStart < distanceToEnd ? 0 : 1
        }

        return Math.max(angle, 0) / totalAngle
    }

    internal mtd const valueToAngle(val: f32)->f32
    {
        let totalAngle = .endAngle - .startAngle
        return .startAngle + (val * totalAngle)
    }

    mtd angleAt(pos: Math.Point)->f32
    {
        let dx = pos.x - .centerX
        let dy = pos.y - .centerY

        // The Y axis points down: atan2(dx, -dy) is 0 at the top and grows clockwise.
        var angle = Math.atan2(dx, -dy) - .startAngle
        while angle < 0
        {
            angle += Math.ConstF32.TwoPi
        }

        while angle > Math.ConstF32.TwoPi
        {
            angle -= Math.ConstF32.TwoPi
        }

        return angle
    }

    // Returns the point at `angle`, clockwise from the top, and `radius` from the track center.
    internal mtd const pointAt(angle, radius: f32)->Math.Vector2
    {
        return {.centerX + Math.sin(angle) * radius, .centerY - Math.cos(angle) * radius}
    }

    mtd drawRangeArc(painter: *Painter)
    {
        let color    = .rangeColor.a ? .rangeColor : .themeColors().circular_RangeArc
        let penSize  = .circleGap ? .circleGap : 4.0
        let pen      = Pen.createSolid(color, penSize)
        let startArc = .valueToAngle(.lowerRatio)
        let endArc   = .valueToAngle(.upperRatio)
        painter.drawArc(.centerX, .centerY, .radius, startArc, endArc, pen)
    }

    mtd drawValueMarker(painter: *Painter, color: Color, value: f32)
    {
        switch #complete .markerForm
        {
        case .None:   return
        case .Circle: .drawCircleMarker(painter, color, value)
        case .Needle: .drawNeedleMarker(painter, color, value)
        }
    }

    mtd drawCircleMarker(painter: *Painter, color: Color, value: f32)
    {
        let pos = .pointAt(.valueToAngle(value), .radius)
        let markerRadius = .themeMetrics().circular_MarkerSize

        let brush = Brush.createSolid(color)
        let pen   = Pen.createSolid(color, 1.5)
        painter.fillCircle(pos.x, pos.y, markerRadius, brush)
        painter.drawCircle(pos.x, pos.y, markerRadius, pen)
    }

    // Draws a line from the track center to the current position, with a pivot and a tip.
    mtd drawNeedleMarker(painter: *Painter, color: Color, value: f32)
    {
        const PivotRadius = 3.0
        const TipRadius   = 2.0

        let center = Math.Vector2{.centerX, .centerY}
        let tip    = .pointAt(.valueToAngle(value), .radius)
        let brush  = Brush.createSolid(color)
        painter.drawLine(center, tip, Pen.createSolid(color, 2.5))
        painter.fillCircle(center.x, center.y, PivotRadius, brush)
        painter.fillCircle(tip.x, tip.y, TipRadius, brush)
    }

    mtd drawSteps(painter: *Painter, color: Color)
    {
        switch #complete .stepForm
        {
        case .None: return
        case .Dot:  .drawStepDots(painter, color)
        case .Tick: .drawStepTicks(painter, color)
        }
    }

    mtd drawStepDots(painter: *Painter, color: Color)
    {
        if .tickCount <= 1
        {
            return
        }

        let totalAngle  = .endAngle - .startAngle
        let stepAngle   = totalAngle / cast(f32, (.tickCount - 1))
        let brush       = Brush.createSolid(color)
        let dotRadius   = (.tickOuterRadiusFactor - .tickInnerRadiusFactor) * 0.5
        let dotDistance = .radius + (.tickOuterRadiusFactor + .tickInnerRadiusFactor) * 0.5

        for i in .tickCount
        {
            let pos = .pointAt(.startAngle + stepAngle * cast(f32, i), dotDistance)
            painter.fillCircle(pos.x, pos.y, dotRadius, brush)
        }
    }

    mtd drawStepTicks(painter: *Painter, color: Color)
    {
        if .tickCount <= 1
        {
            return
        }

        let totalAngle = .endAngle - .startAngle
        let stepAngle  = totalAngle / cast(f32, (.tickCount - 1))
        let pen        = Pen.createSolid(color, 3.0)

        let innerRadius = .radius + .tickInnerRadiusFactor
        let outerRadius = .radius + .tickOuterRadiusFactor

        for i in .tickCount
        {
            let angle = .startAngle + stepAngle * cast(f32, i)
            painter.drawLine(.pointAt(angle, innerRadius), .pointAt(angle, outerRadius), pen)
        }
    }

    mtd drawCircularTrack(painter: *Painter, color: Color)
    {
        let pen = Pen.createSolid(color, 2.0)
        painter.drawCircle(.centerX, .centerY, .radius - .circleGap * 0.5, pen)
        if .circleGap != 0
        {
            painter.drawCircle(.centerX, .centerY, .radius + .circleGap * 0.5, pen)
        }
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
        .updateGeometry()

        if .isLowerHot or .isUpperHot
        {
            .invalidate()
            .isLowerHot, .isUpperHot = false
        }

        // Check value2 first if range mode (like in horizontal slider)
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

        // Check value1
        let rect = .firstThumbRect()
        if rect.contains(pos)
        {
            .isLowerHot = true
            .invalidate()
        }
    }

    mtd thumbRectAt(val, size: f32)->Math.Rectangle
    {
        .updateGeometry()

        let center = .pointAt(.valueToAngle(val), .radius)
        return {center.x - size, center.y - size, size * 2, size * 2}
    }

    mtd firstThumbRect()->Math.Rectangle => .thumbRectAt(.lowerRatio, .themeMetrics().circular_MarkerSize)

    mtd secondThumbRect()->Math.Rectangle => .thumbRectAt(.upperRatio, .themeMetrics().circular_MarkerSize)

    mtd startChange()
    {
        .sigStartChange.call(me)
    }

    mtd endChange()
    {
        .sigEndChange.call(me)
    }
}

impl Circular
{
    // Returns the single value, or the lower value in range mode.
    mtd const value()->f32 => .lowerValue()

    // Returns the lower value in configured value-space units.
    mtd const lowerValue()->f32 => .readAt(.lowerRatio, .flags.has(.Integer))

    // Returns the upper value in configured value-space units.
    mtd const upperValue()->f32 => .readAt(.upperRatio, .flags.has(.Integer))

    // Returns the inclusive minimum accepted by the control.
    mtd const minimum()->f32 => .min

    // Returns the inclusive maximum accepted by the control.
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
    // [[Gui.Circular.sigChanged]] is still emitted when the effective value changes.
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

    // Configures the clockwise angular span used for the value range.
    mtd setAngleRange(startAngle, endAngle: Math.Angle)
    {
        Swag.assert(endAngle.radians > startAngle.radians)
        Swag.assert((endAngle.radians - startAngle.radians) <= Math.ConstF32.TwoPi)
        .startAngle = startAngle.radians
        .endAngle   = endAngle.radians
        .invalidate()
    }

    // Changes the visual form of step indicators.
    mtd setStepForm(form: CircularStepForm)
    {
        if .stepForm == form
        {
            return
        }

        .stepForm = form
        .invalidate()
    }

    // Changes the number of dot or tick step indicators.
    mtd setStepCount(count: u32)
    {
        if .tickCount == count
        {
            return
        }

        .tickCount = count
        .invalidate()
    }

    // Creates a circular slider, optionally with independent range markers.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null, range = false)->*Circular
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        var pos = position

        if pos.width == 0
        {
            pos.width = parent.themeMetrics().circular_Size
        }

        if pos.height == 0
        {
            pos.height = pos.width
        }

        let res = Wnd.create!{Circular}(parent, null, pos, id)
        res.focusPolicy = .Click
        if range
        {
            res.flags.add(.Range)
        }

        return res
    }
}
