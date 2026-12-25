using Core, Pixel, Gui

// The area overlay: the chosen zone at full brightness with a 1 px Voltage edge, its
// size in a mono chip, and, while a zone is dragged, a pixel loupe with a Voltage crosshair.
const AreaChipPadding = 8.0      // Air inside the size chip and the loupe reading.
const AreaChipGap     = 6.0      // Air between the size chip and the zone.
const AreaLoupeRadius = 60.0     // Radius of the pixel loupe.
const AreaLoupePixels = 21.0     // Desktop pixels across the loupe; odd, so one sits in the middle.
const AreaLoupeOffset = 28.0     // Distance between the pointer and the loupe.

// The overlay over the frozen desktop where the user drags the area to capture.
struct CaptureRectWnd
{
    using wnd: Wnd

    late main:     *MainWnd
    startGrab:     bool
    tryStartGrab:  bool
    autoGrab:      bool     // W temporarily previews the window under the pointer.
    detachWindow:  bool     // A keeps a selected area at screen coordinates.
    attachArea:    bool     // A opts a manually drawn area into following its window.
    clickStartPos: Math.Point

    // Where the pointer is, in logical units, for the loupe.
    pointer: Math.Point
    hints:   maybe *CaptureHints
}

impl IWnd for CaptureRectWnd
{
    mtd impl onSysCommandEvent(evt: *SysCommandEvent)
    {
        evt.accepted = evt.kind == .Close
        if evt.accepted
        {
            g_Exit = true
        }
    }

    mtd testAutoGrab()
    {
        let pt     = Input.mousePosition()
        let window = getCaptureWindowAtPos(unwrap .surface, pt.x, pt.y)
        let r      = screenToDesktopRect(window.rect)
        if not r.isEmpty()
        {
            g_StartGrabX      = r.x
            g_StartGrabY      = r.y
            g_EndGrabX        = r.right()
            g_EndGrabY        = r.bottom()
            g_CaptureWindow   = window.info
            g_CaptureAnchored = window.info.nativeWindow != 0 and not .detachWindow
        }
        else
        {
            g_StartGrabX, g_EndGrabX = 0
            g_StartGrabY, g_EndGrabY = 0
            g_CaptureWindow          = {}
            g_CaptureAnchored        = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed and evt.key == .Escape and evt.modifiers == .None
        {
            g_Exit = true
        }

        if evt.kind == .Pressed and evt.key == .W and evt.modifiers == .None and not .startGrab
        {
            .autoGrab = true
            .testAutoGrab()
        }

        if evt.kind == .Released and evt.key == .W and evt.modifiers == .None and not .startGrab
        {
            .autoGrab                = false
            g_StartGrabX, g_EndGrabX = 0
            g_StartGrabY, g_EndGrabY = 0
            g_CaptureWindow          = {}
            g_CaptureAnchored        = false
        }

        if evt.kind == .Pressed and evt.key == .A and evt.modifiers == .None
        {
            if .autoGrab
            {
                .detachWindow     = not .detachWindow
                g_CaptureAnchored = g_CaptureWindow.nativeWindow != 0 and not .detachWindow
            }
            else
            {
                .attachArea = not .attachArea
            }
        }

        // Enter takes the zone on screen, as a click without a drag does.
        if evt.kind == .Pressed and
           evt.key == .Enter and
           evt.modifiers == .None and
           not getGrabRect().isEmpty()
        {
            g_GrabDone = true
            g_Exit     = true
        }

        .invalidate()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        // Grab coordinates are canonical desktop-physical pixels (they crop the
        // physical desktop image); the event position is logical surface units.
        let k        = .deviceScale()
        let physPosX = evt.surfacePos.x * k
        let physPosY = evt.surfacePos.y * k
        .pointer = evt.surfacePos
        .hints?.placeAt({g_DesktopX + physPosX, g_DesktopY + physPosY})

        switch evt.kind
        {
        case .Pressed where evt.button == .Right:
            if .startGrab or .tryStartGrab
            {
                // Abandon only the rectangle in progress. The first drag's release must not
                // accept the auto-detected zone, and the pointer can start a new drag.
                .startGrab               = false
                .tryStartGrab            = false
                .autoGrab                = false
                g_StartGrabX, g_EndGrabX = physPosX
                g_StartGrabY, g_EndGrabY = physPosY
                g_CaptureWindow          = {}
                g_CaptureAnchored        = false
                .invalidate()
            }
            else
            {
                g_Exit = true
            }

        case .Pressed where evt.button == .Left:
            .tryStartGrab    = true
            .clickStartPos.x = physPosX
            .clickStartPos.y = physPosY

        case .Released where evt.button == .Left:

            // If we're still in tryStartGrab mode (didn't move mouse significantly)
            if .tryStartGrab and .autoGrab and not getGrabRect().isEmpty()
            {
                // A click accepts the window only while W is held.
                g_GrabDone = true
                g_Exit     = true
            }
            else if .startGrab
            {
                g_EndGrabX = physPosX
                g_EndGrabY = physPosY

                // Resolve which window owns the manually selected rectangle.
                let rect       = getGrabRect()
                let screenRect = Math.Rectangle{g_DesktopX + rect.x, g_DesktopY + rect.y, rect.width, rect.height}
                g_CaptureWindow   = getCaptureWindowForRect(unwrap .surface, screenRect)
                g_CaptureAnchored = g_CaptureWindow.nativeWindow != 0 and .attachArea
                g_GrabDone        = true
                g_Exit            = true
            }

            .tryStartGrab = false

        case .Move where .tryStartGrab:

            // Wait for more than one device pixel of movement before switching modes.
            if Math.abs(physPosX - .clickStartPos.x) > k or
               Math.abs(physPosY - .clickStartPos.y) > k
            {
                // A drag selects a rectangle instead of accepting the auto-grab.
                .tryStartGrab     = false
                .startGrab        = true
                .autoGrab         = false
                g_CaptureWindow   = {}
                g_CaptureAnchored = false

                // Anchor the manual rectangle at the original press location.
                g_StartGrabX = .clickStartPos.x
                g_StartGrabY = .clickStartPos.y
                g_EndGrabX   = physPosX
                g_EndGrabY   = physPosY
                .invalidate()
            }

        case .Move where .startGrab:
            g_EndGrabX = physPosX
            g_EndGrabY = physPosY
            .invalidate()

        case .Move:

            // A held W previews the exact window boundary, without moving a rectangle
            // around the desktop during ordinary area selection.
            if .autoGrab and not .startGrab
            {
                .testAutoGrab()
                .invalidate()
            }

        default:
            break
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let grabRect = getGrabRect()

        let painter = evt.paintContext.painter
        painter.setInterpolationMode(.Linear)

        // Dim the desktop around the zone in opaque, tinted texture draws. The shader
        // multiplies the texture by the brush color, so a gray tint darkens the image
        // exactly like the former {0,0,0,100} black overlay (100/255 ~= 0.61 -> 155),
        // but without alpha-blending the entire virtual desktop every frame.
        let dimTint: Color = {155, 155, 155, 255}

        // The grab rectangle lives in desktop-physical pixels; drawing works in
        // logical surface units.
        let k       = .deviceScale()
        var dstGrab = grabRect
        dstGrab.x      /= k
        dstGrab.y      /= k
        dstGrab.width  /= k
        dstGrab.height /= k
        .paintDimmedDesktop(painter, dstGrab, dimTint)

        // Draw the selected region at full brightness from the same texture. The
        // desktop texture texels are physical desktop pixels, so the grab rect is
        // the source rect directly.
        if not grabRect.isEmpty()
        {
            painter.drawTexture(dstGrab, grabRect, g_DesktopTexture)
        }

        // The cursor, where it stood, when the capture keeps it.
        if .main.captureOptions.captureCursor and g_CursorTexture.isValid()
        {
            let patch = g_CursorPatchRect
            painter.drawTexture({patch.x / k, patch.y / k, patch.width / k, patch.height / k}, g_CursorTexture, dimTint)
            let inside = Math.Rectangle.intersect(patch, grabRect)
            if not inside.isEmpty()
            {
                let src = Math.Rectangle{inside.x - patch.x, inside.y - patch.y, inside.width, inside.height}
                painter.drawTexture({inside.x / k, inside.y / k, inside.width / k, inside.height / k}, src, g_CursorTexture)
            }
        }

        // A hairline in the signature states where the edge is, and nothing more lies on the
        // pixels about to be captured.
        let colors = .themeColors()
        painter.setParams(.Antialiased)
        if not grabRect.isEmpty()
        {
            paintZoneEdge(painter, dstGrab, colors.signature)
        }

        // Crosshair guides - only in manual grab mode. The cursor sits on the dragged
        // corner, so split each line around the selection instead of running it along
        // (and hiding it behind) the rectangle border. The cross then meets the corner
        // and stays clearly visible over the dimmed background.
        if .main.captureOptions.drawCross and not .autoGrab
        {
            // Translucent: the cross has to guide the eye without cutting the image.
            let cross: Color = {255, 255, 255, 110}
            let endX         = g_EndGrabX / k
            let endY         = g_EndGrabY / k
            painter.drawLine(endX, 0, endX, dstGrab.y, cross)
            painter.drawLine(endX, dstGrab.bottom(), endX, cast(f32, g_ScreenHeight) / k, cross)
            painter.drawLine(0, endY, dstGrab.x, endY, cross)
            painter.drawLine(dstGrab.right(), endY, cast(f32, g_ScreenWidth) / k, endY, cross)
        }

        .paintSizeChip(painter, grabRect, dstGrab)

        // The loupe serves the corner being dragged; while the zone follows the windows, the
        // pointer only names a window and the loupe would hide the work beside it.
        if .startGrab
        {
            .paintLoupe(painter)
        }
    }
}

impl CaptureRectWnd
{
    // Draws the frozen desktop tinted by `dim` everywhere but under `zone`, which covers its own
    // pixels: a large zone costs what a small one does.
    //
    // Clipping rounds to logical units, so the bands reach under the zone up to the next one: at a
    // fractional scale they would otherwise stop short of it and leave a black line.
    private mtd paintDimmedDesktop(painter: *Painter, zone: Math.Rectangle, dim: Color)
    {
        let left   = Math.ceil(zone.x)
        let top    = Math.ceil(zone.y)
        let right  = Math.floor(zone.right())
        let bottom = Math.floor(zone.bottom())
        if right <= left or bottom <= top
        {
            painter.drawTexture(.position, g_DesktopTexture, dim)
            return
        }

        let room = .position
        let bands: [4] Math.Rectangle = [
            Math.Rectangle{room.x, room.y, room.width, top - room.y},
            Math.Rectangle{room.x, bottom, room.width, room.bottom() - bottom},
            Math.Rectangle{room.x, top, left - room.x, bottom - top},
            Math.Rectangle{right, top, room.right() - right, bottom - top}]
        for band in bands where band.width > 0 and band.height > 0
        {
            painter.pushClippingRect(band)
            painter.drawTexture(room, g_DesktopTexture, dim)
            painter.popClippingRect()
        }
    }

    // Draws the hairline just inside the edge of `zone` as four strips. A stroked rectangle would
    // make the renderer clear and blend an alpha scratch over the whole zone at every move.
    private func paintZoneEdge(painter: *Painter, zone: Math.Rectangle, color: Color)
    {
        let pen    = painter.hairline(1)
        let left   = painter.snapToDeviceX(zone.x)
        let top    = painter.snapToDeviceY(zone.y)
        let right  = painter.snapToDeviceX(zone.right())
        let bottom = painter.snapToDeviceY(zone.bottom())
        painter.fillRect(left, top, right - left, pen, color)
        painter.fillRect(left, bottom - pen, right - left, pen, color)
        painter.fillRect(left, top + pen, pen, bottom - top - 2 * pen, color)
        painter.fillRect(right - pen, top + pen, pen, bottom - top - 2 * pen, color)
    }

    // The keys stand on floating ground because the frozen desktop can be any picture.
    mtd createHints()
        where ends .children
        where ends any MainWnd
        where ends me
    {
        .hints = CaptureHints.create(me, .main)
        with .hints.line
        {
            .setGrounded(true)
            .addHint("W", appStrings().hint_AimWindow)
            .addHint("A", appStrings().hint_AimAttach)
            .addHint(Gui.strings().key_Escape, appStrings().hint_Cancel)
        }

        .hints.placeAt(Input.mousePosition())
    }

    // Writes what the capture keeps and the size of the zone, in physical desktop pixels — the size
    // of the captured image — in a mono chip standing on the top edge of the zone, or inside it
    // when the screen has no room above.
    mtd paintSizeChip(painter: *Painter, grabRect, dstGrab: Math.Rectangle)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        if grabRect.width <= 0 or grabRect.height <= 0
        {
            return
        }

        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let font    = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
        let media   = kindName(g_CaptureMedia)
        let text    = Format.toString("% · % × %", media, grabRect.width, grabRect.height)
        let anchor  = g_CaptureWindow.nativeWindow ?
                      captureTargetLabel() : String{}
        let anchorText = anchor.count ? Format.toString(" · %  A", anchor) : String{}
        let width      = Painter.measureString(text, font).width +
                         Painter.measureString(anchorText, font).width + 2 * AreaChipPadding
        let height = font.height + AreaChipPadding

        var chip = Math.Rectangle{dstGrab.x, dstGrab.y - height - AreaChipGap, width, height}
        if chip.y < 0
        {
            chip.y = dstGrab.y + AreaChipGap
        }

        painter.fillRoundRect(chip, metrics.corner_Chip, metrics.corner_Chip, colors.surface)

        let top = font.opticalLineTop(chip.vertCenter())
        let x   = chip.x + AreaChipPadding
        painter.drawString(x, top, text, font, colors.text)
        painter.drawString(x + Painter.measureString(text, font).width,
                           top,
                           anchorText,
                           font,
                           colors.faintText)
    }

    // Draws the pixels around the pointer enlarged in a round loupe beside it, on their grid, the
    // pixel under the pointer marked by a Voltage crosshair, and its position under the loupe.
    mtd paintLoupe(painter: *Painter)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let k       = .deviceScale()
        let screen  = .clientRect()
        let r       = AreaLoupeRadius

        var cx = .pointer.x + AreaLoupeOffset + r
        var cy = .pointer.y + AreaLoupeOffset + r
        if cx + r > screen.right()
        {
            cx = .pointer.x - AreaLoupeOffset - r
        }

        if cy + r + 32 > screen.bottom()
        {
            cy = .pointer.y - AreaLoupeOffset - r
        }

        // The source is a square of desktop pixels centred on the one under the pointer.
        let px   = Math.floor(.pointer.x * k)
        let py   = Math.floor(.pointer.y * k)
        let half = Math.floor(AreaLoupePixels * 0.5)
        let src  = Math.Rectangle{px - half, py - half, AreaLoupePixels, AreaLoupePixels}
        let dst  = Math.Rectangle{cx - r, cy - r, 2 * r, 2 * r}
        let cell = 2 * r / AreaLoupePixels

        painter.startClippingRegion()
        painter.fillCircle(cx, cy, r, Argb.White)
        painter.endClippingRegion()
        painter.setInterpolationMode(.Pixel)
        painter.fillRect(dst, colors.ground)
        painter.drawTexture(dst, src, g_DesktopTexture)
        painter.setInterpolationMode(.Linear)

        let grid = Color.fromArgb(40, Argb.Black)
        for i in 1 until cast(s32, AreaLoupePixels)
        {
            let d = cast(f32, i) * cell
            painter.drawLine(dst.x + d, dst.y, dst.x + d, dst.bottom(), grid, 1)
            painter.drawLine(dst.x, dst.y + d, dst.right(), dst.y + d, grid, 1)
        }

        painter.drawLine(cx, dst.y, cx, dst.bottom(), colors.signature, 1)
        painter.drawLine(dst.x, cy, dst.right(), cy, colors.signature, 1)
        painter.resetClippingRegion()

        painter.setParams(.Antialiased)
        painter.drawCircle(cx, cy, r, colors.surface, 3)
        painter.drawCircle(cx, cy, r + 1.5, colors.line, 1)

        // The position under the loupe, a measure in the fixed-width family.
        let font  = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
        let text  = Format.toString("x % · y %", cast(s32, px + g_DesktopX), cast(s32, py + g_DesktopY))
        let width = Painter.measureString(text, font).width + 2 * AreaChipPadding
        let chip  = Math.Rectangle{Math.round(cx - width * 0.5), cy + r + AreaChipGap, width, font.height + AreaChipPadding}
        painter.fillRoundRect(chip, metrics.corner_Chip, metrics.corner_Chip, colors.surface)
        painter.drawString(chip.x + AreaChipPadding, font.opticalLineTop(chip.vertCenter()), text, font, colors.text)
    }
}
