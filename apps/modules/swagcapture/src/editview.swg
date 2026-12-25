using Core, Gui, Pixel

// How much the desktop around the zone of the in-place editor is darkened, out of 255.
const InPlaceDimAlpha = 110_u8

// The editor surface: the capture at its zoom, inside a margin, and the mouse edits on its forms.
// Air around the picture where a press still reaches its edges and their handles, not the ground.
const GroundPictureMargin = 12.0

// How near the edges of the picture, inside or out, the pointer brings out the handles that
// resize it. Away from them the picture shows no handle, so the only handles on screen are those
// of the selection.
const CaptureEdgeReach = 28.0

// Let a wheel gesture settle before rebuilding form layers at its final zoom.
const ZoomRefineDelay: Time.Duration = 180_ms

// The chip above the zone of the in-place editor, which holds the kind control and writes the
// size of the capture (see [[EditView.inPlaceSizeChip]]).
struct InPlaceSizeChip
{
    rect:      Math.Rectangle     // Where the chip stands, in view pixels.
    text:      String             // The size it writes.
    late font: *Font              // The font it writes it in.
    pad:       f32                // The air inside the chip around its content.
}

struct EditView
{
    using wnd:   Wnd
    late main:   *MainWnd
    late scroll: *ScrollWnd
    #[Swag.Owns]
    capture:           maybe *Capture
    inPlaceKindButton: maybe *IconButton
    zoom:              f32  = 1
    viewMargin:        f32  = 32
    firstPaint:        bool = true
    zoomTimer:         maybe *Gui.Timer

    // Set by [EditView.setInPlaceEdit], which owns the zoom from then on.
    readonly inPlaceEdit: bool

    // The words of a form typed in place (see inlinetext.swg): a field per line over the form,
    // the form, what it gives the fields, their font, and the angle the form turns back to.
    textLines:  Array!{*EditBox}
    textForm:   maybe *BaseForm
    textSpec:   InlineText
    textFont:   FontFamily
    textRotate: f32

    // Whether the pointer is near the edges of the picture, which shows the handles resizing it.
    pointerNearEdges: bool
}

impl IWnd for EditView
{
    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .zoomTimer
        {
            return
        }

        .stopTimer(ref .zoomTimer)
        .invalidate()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .zoomTimer)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        evt.accepted = false
        if not .capture
        {
            return
        }

        if evt.button == .Left and (evt.kind == .Pressed or evt.kind == .DoubleClick)
        {
            .main.timeline?.stop()
        }

        .followPointerNearEdges(evt)

        // A double click on a form with words types them in place.
        if evt.kind == .DoubleClick and evt.button == .Left and .capture.hotForm < .capture.forms.count
        {
            let form = .capture.forms[.capture.hotForm]
            if inlineTextOf(form).found
            {
                .capture.selection.clear()
                .capture.selection.add(.capture.hotForm)
                .capture.selectionHasChanged()
                .beginTextEdit(form)
                evt.accepted = true
                return
            }
        }

        if .capture.mouse(me, evt)
        {
            // A step of a body drag or a create drag repaints only the region it changed
            // (Capture.invalidateMovedRegion): a full repaint here would draw every form on
            // each move of the pointer.
            let mode = .capture.mouseMode
            if evt.kind != .Move or (mode != .Moving and mode != .Creating)
            {
                .invalidate()
            }

            evt.accepted = true
            .setFocus()

            // The mini-bar stands beside the selection, so it follows a form being moved.
            .main.placeMiniBar()
            return
        }

        switch evt.kind
        {
        case .Wheel where not .inPlaceEdit:
            if evt.modifiers & .Control
            {
                evt.accepted = true
                .setZoom(zoomStep(.zoom, up: evt.delta.y > 0), true)
            }

        default:
            break
        }
    }

    // Enter on the one selected form with words types them in place. The in-place editor keeps
    // Enter for copying the capture, and types words on a double click or F2.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed or
           evt.key != .Return or
           not evt.modifiers.equals(.None) or
           .inPlaceEdit
        {
            return
        }

        let capture = .capture
        if not capture or capture.selection.count != 1
        {
            return
        }

        let form = capture.forms[capture.selection[0]]
        if not inlineTextOf(form).found
        {
            return
        }

        .beginTextEdit(form)
        evt.accepted = true
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .firstPaint
        {
            .zoomToFit(false)
            .firstPaint = false
        }

        let painter = evt.paintContext.painter

        // The capture lies on the ground of the window, which nothing frames: the work area is
        // the window itself.
        let matte = .main.editorOptions.editBackColor.a ? .main.editorOptions.editBackColor : .themeColors().ground

        var rect = .clientRect()
        rect.offset(.scrollPos)
        painter.fillRect(rect, matte)
        if not .capture
        {
            return
        }

        // Dim the matte, then paint the opaque capture back over its center: what a form draws
        // outside the capture shows through the dim, or not at all when the view clips to it.
        let captureRect = .getCaptureRect()
        var col         = matte
        col.a = .main.editorOptions.clipToSelection ? 255 : 200
        painter.fillRect(rect, col)

        var clip = rect
        clip.inflate(100, 100)
        .capture.paint(painter, clip, captureRect)

        // In place, the desktop stays dimmed around the zone, which keeps a white hairline and
        // says its size in a mono chip.
        if .inPlaceEdit
        {
            .paintInPlaceZone(painter, captureRect)
        }

        painter.pushTransform()
        painter.translateTransform(captureRect.x, captureRect.y)
        .capture.gizmo.rect = Math.Rectangle{0, 0, captureRect.width, captureRect.height}

        // The drag is where the minimum capture size is enforced, so the undo record the
        // gizmo produces is already valid and stays an exact inverse of itself. The gizmo
        // works in view pixels, hence the zoom. There is no maximum: a capture is as wide
        // as the screens it was taken from.
        .capture.gizmo.minSizeX = Capture.MinSize * .zoom
        .capture.gizmo.minSizeY = Capture.MinSize * .zoom

        // The handles that resize the capture take the selection ink, like those of a form. They
        // stand where they serve: near the pointer at the edges, during their own drag, and all
        // the time in place, where the zone is what the reader adjusts.
        if .showsCaptureHandles()
        {
            .capture.gizmo.paint(painter, false, selectionInk())
        }
        else
        {
            .capture.gizmo.placeAnchors()
        }

        painter.popTransform()
    }
}

impl EditView
{
    // Reports whether the handles that resize the picture are shown.
    mtd showsCaptureHandles()->bool
    {
        let capture = .capture
        if not capture
        {
            return false
        }

        return .inPlaceEdit or
               .pointerNearEdges or
               capture.gizmo.moving or
               capture.gizmo.hotAnchor != Swag.U32.Max
    }

    // Follows the pointer near the edges of the picture, and repaints when the handles come or go.
    mtd followPointerNearEdges(evt: *MouseEvent)
    {
        var near = false
        if evt.kind != .Leave and .capture
        {
            let pos     = .surfaceToLocal(evt.surfacePos) + .scrollPos
            let picture = .getCaptureRect()
            var outer   = picture
            outer.inflate(CaptureEdgeReach)
            var inner = picture
            inner.inflate(-CaptureEdgeReach)
            near = outer.contains(pos) and (inner.width <= 0 or inner.height <= 0 or not inner.contains(pos))
        }

        if near == .pointerNearEdges
        {
            return
        }

        .pointerNearEdges = near
        .invalidate()
    }

    // Reports whether `surfacePos` falls on the ground around the picture, which moves the window
    // rather than the work.
    //
    // A tool that draws would only start a form off the picture there, so the ground is the
    // window's: nothing floats over it, and no form or handle of the picture stands there. The
    // selection tool keeps the ground for its lasso. Without a picture, the whole view is ground.
    mtd isWindowGround(surfacePos: Math.Point)->bool
    {
        if .inPlaceEdit or .textForm or not .isVisible()
        {
            return false
        }

        let root = .surface?.wnd
        if not root or root.windowAt(surfacePos.x, surfacePos.y, true) != me
        {
            return false
        }

        if not .capture
        {
            return true
        }

        if .main.editMode == .Selection or .capture.mouseMode != .None
        {
            return false
        }

        // The handles that resize the picture stand across its edges.
        var pos     = .surfaceToLocal(surfacePos) + .scrollPos
        var picture = .capture.paintRect
        picture.inflate(GroundPictureMargin)
        if picture.contains(pos)
        {
            return false
        }

        pos.x -= .capture.paintRect.x
        pos.y -= .capture.paintRect.y
        return .capture.hitTest(pos) == Swag.U64.Max
    }

    mtd opDrop()
    {
        Memory.delete(.capture)
    }

    // Dims the desktop around the zone the in-place editor shows, rings the zone with a white
    // hairline and writes its size, in desktop pixels, in a mono chip on its top edge.
    mtd paintInPlaceZone(painter: *Painter, zone: Math.Rectangle)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let view = .clientRect()
        let veil = Color.fromArgb(InPlaceDimAlpha, Argb.Black)
        painter.fillRect(Math.Rectangle{view.x, view.y, view.width, zone.y - view.y}, veil)
        painter.fillRect(Math.Rectangle{view.x, zone.bottom(), view.width, view.bottom() - zone.bottom()}, veil)
        painter.fillRect(Math.Rectangle{view.x, zone.y, zone.x - view.x, zone.height}, veil)
        painter.fillRect(Math.Rectangle{zone.right(), zone.y, view.right() - zone.right(), zone.height}, veil)
        painter.setParams(.Default)
        painter.drawRect(zone, Argb.White, 1)

        let metrics = .themeMetrics()
        let chip    = .inPlaceSizeChip(zone)
        let textX   = chip.rect.x + chip.pad + .inPlaceChipLeading(chip.pad)
        painter.setParams(.Antialiased)
        painter.fillRoundRect(chip.rect, metrics.corner_Chip, metrics.corner_Chip, .themeColors().surface)
        painter.drawString(textX, chip.font.opticalLineTop(chip.rect.vertCenter()), chip.text, chip.font, .themeColors().text)
    }

    // Returns the room the kind button and its gap take before the size in the chip, if any.
    mtd inPlaceChipLeading(pad: f32)->f32
    {
        let buttonWidth = .inPlaceKindButton ? .inPlaceKindButton.position.width : 0.0
        if buttonWidth <= 0
        {
            return 0
        }

        return buttonWidth + .themeMetrics().menuPopup_IconTextMargin + pad * 0.5
    }

    // Returns the chip at the top edge of the in-place `zone` that holds the kind control and
    // the size of the capture: where it stands, the size it writes, in what font, and its inner
    // padding. The painting of the chip and the placing of its buttons share it.
    mtd inPlaceSizeChip(zone: Math.Rectangle)->InPlaceSizeChip
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        var result: #returntype
        let metrics = .themeMetrics()
        let capture = unwrap .capture
        result.font = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
        result.text = Format.toString("% × %", capture.width, capture.height)
        result.pad  = metrics.hintLine_KeyGap

        let textWidth  = Painter.measureString(result.text, result.font).width
        let textHeight = result.font.height
        let width      = .inPlaceChipLeading(result.pad) + textWidth + 2 * result.pad
        let bounds     = .clientRect()
        let x          = Math.clamp(zone.x, bounds.x, Math.max(bounds.x, bounds.right() - width))
        result.rect = {x, zone.y - textHeight - result.pad - metrics.miniBar_Padding, width, textHeight + result.pad}
        return result
    }

    // Returns where the capture is painted in the view at the current zoom: centered, or at the
    // grabbed area in the in-place editor.
    mtd getCaptureRect()->Math.Rectangle
    {
        var captureRect: #returntype
        let rect    = .scroll.scrollableClientRect()
        let capture = unwrap .capture
        captureRect.width  = capture.width * .zoom
        captureRect.height = capture.height * .zoom
        if .inPlaceEdit
        {
            // The grab origin is a desktop-physical pixel position and the view draws in
            // logical units, so it converts through the zoom like every other capture
            // measurement. The rectangle stays fractional: a whole desktop pixel is not a
            // whole logical unit on a scaled display, and rounding here would slide the
            // capture off the desktop showing through underneath.
            captureRect.x = -capture.backImagePos.x * .zoom
            captureRect.y = -capture.backImagePos.y * .zoom
            return captureRect
        }

        // Centred in the room the dock and the inspector leave, so neither covers the capture.
        let insets = .main.floatingInsets()
        captureRect.x = rect.x + insets.left + (rect.width - insets.left - insets.right) * 0.5 - captureRect.width * 0.5
        captureRect.y = rect.vertCenter() - captureRect.height * 0.5
        captureRect.round()
        return captureRect
    }

    const MinZoom = 0.1
    const MaxZoom = 10.0

    // The levels the zoom commands and the Control wheel step through: about a third apart at
    // every scale, and through 100% so the actual size is always within reach.
    const ZoomStops: [15] f32 = [0.1, 0.15, 0.2, 0.25, 0.33, 0.5, 0.67, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 10.0]

    // Returns the stop after `zoom` towards larger levels with `up`, towards smaller ones without;
    // a zoom between two stops, as a fit leaves it, goes to the nearer stop in that direction.
    func zoomStep(zoom: f32, up: bool)->f32
    {
        if up
        {
            for stop in ZoomStops where stop > zoom * 1.001
            {
                return stop
            }

            return cast(f32, MaxZoom)
        }

        for i in ZoomStops.count
        {
            let stop = ZoomStops[ZoomStops.count - 1 - i]
            if stop < zoom * 0.999
            {
                return stop
            }
        }

        return cast(f32, MinZoom)
    }

    // Locks the view onto the desktop underneath, at one capture texel per device pixel.
    //
    // The in-place overlay draws the captured desktop back over the real one, so its zoom is
    // a consequence of the surface density and not a user setting: [zoomIn], [zoomOut],
    // [zoomToFit] and [setZoom] stop answering once this mode is on.
    mtd setInPlaceEdit(deviceScale: f32)
    {
        .inPlaceEdit = true
        .applyZoom(1.0 / deviceScale)
    }

    mtd setZoom(z: f32, mouseCenter = false)
    {
        if .inPlaceEdit
        {
            return
        }

        .applyZoom(z, mouseCenter)
    }

    // Sets the zoom to `z`; with `mouseCenter`, scrolls so the point under the mouse stays put.
    private mtd applyZoom(z: f32, mouseCenter = false)
    {
        // Without a capture there is nothing to measure or scroll: keep the zoom for the next one.
        if not .capture
        {
            .zoom = Math.clamp(z, MinZoom, MaxZoom)
            return
        }

        let previousZoom = .zoom
        var mousePos, mousePos1: Math.Point
        if mouseCenter
        {
            mousePos  = .app().mouse.position()
            mousePos  = .screenToSurface(mousePos)
            mousePos  = .surfaceToLocal(mousePos)
            mousePos1 = mousePos + .scrollPos
            let before = .getCaptureRect()
            mousePos1 -= Math.Point{before.x, before.y}
            mousePos1 /= .zoom
        }

        .zoom = Math.clamp(z, MinZoom, MaxZoom)
        let captureRect = .getCaptureRect()
        var insets: FloatingInsets
        if not .inPlaceEdit
        {
            insets = .main.floatingInsets()
        }

        .scroll.setScrollSize(captureRect.width + (2 * .viewMargin) + insets.left + insets.right, captureRect.height + (2 * .viewMargin))

        if mouseCenter
        {
            // Updating the virtual extent also moves its centred capture origin.
            let after = .getCaptureRect()
            mousePos1 *= .zoom
            mousePos1 += Math.Point{after.x, after.y}
            mousePos1 -= mousePos
            .scroll.setScrollPos(mousePos1.x, mousePos1.y)
        }

        let capture = .capture
        if not .inPlaceEdit and
           previousZoom != .zoom and
           capture != null and
           capture.formCaches.count != 0
        {
            .stopTimer(ref .zoomTimer)
            .zoomTimer = .addTimer(ZoomRefineDelay)
        }

        .invalidate()
    }

    mtd canZoomIn()  => not .inPlaceEdit and not Math.isEqualEpsilon(.zoom, MaxZoom, 0.001)
    mtd canZoomOut() => not .inPlaceEdit and not Math.isEqualEpsilon(.zoom, cast(f32, MinZoom), 0.001)

    mtd zoomIn()
    {
        .setZoom(zoomStep(.zoom, up: true))
    }

    mtd zoomOut()
    {
        .setZoom(zoomStep(.zoom, up: false))
    }

    // Zooms so the whole capture fits in the view, never past 100% unless `canZoom`.
    mtd zoomToFit(canZoom = true)
    {
        if .inPlaceEdit or not .capture
        {
            return
        }

        // A degenerate (zero-sized) capture would divide by zero below.
        if .capture.width == 0 or .capture.height == 0
        {
            return
        }

        let insets = .main.floatingInsets()
        var rect   = .clientRect()
        rect.inflate(-.viewMargin * 2)
        rect.width -= insets.left + insets.right

        var zx = rect.width / .capture.width
        var zy = rect.height / .capture.height

        if not canZoom
        {
            zx = Math.min(zx, 1)
            zy = Math.min(zy, 1)
        }

        .setZoom(Math.min(zx, zy))
    }

    mtd setCapture(c: maybe *Capture)
    {
        .stopTimer(ref .zoomTimer)
        if .capture
        {
            if .capture.isPrivate()
            {
                .main.timeline?.forgetPrivateCapture()
            }

            Memory.delete(.capture)
        }

        .capture = c
        .capture?.setup(me)
        if .main != null
        {
            .main.captureHasChanged()
            .main.updateState()

            // A timed capture whose media is gone opens empty: say why.
            if c and c.isTimed() and c.mediaMissing
            {
                .main.reportFailure(appStrings().msg_MissingFrames,
                                    Path.fileName(c.mediaFile()) orelse "")
            }
        }

        .invalidate()
    }

    // Transfers the previous document to a caller that can retain or delete it.
    mtd replaceCapture(c: *Capture)->maybe *Capture
    {
        let previous = .capture
        if previous and previous.isPrivate()
        {
            .setCapture(c)
            return null
        }

        .capture = null
        .setCapture(c)
        return previous
    }
}
