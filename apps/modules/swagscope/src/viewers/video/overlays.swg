#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui, Video, Audio

private
{
    const SeekOverlaySize    = Math.Point{112, 64}
    const SeekOverlayOffsetY = 56.0
    const SeekOverlayLifetime: Time.Duration = 650_ms

    // Subtitle readability effects are proportional to the text, so every text size keeps the
    // same look. Widths are distance-field units (0.1 is 4% of the em); offsets and paddings
    // are fractions of the font size.
    const SubtitleLineGap        = 4_f32
    const SubtitleEdgeColor      = 0xE6000000_u32
    const SubtitleBackdropColor  = 0xA6000000_u32
    const SubtitleOutlineWidth   = 0.18_f32
    const SubtitleShadowOffset   = 0.06_f32
    const SubtitleShadowDilate   = 0.08_f32
    const SubtitleShadowSoftness = 0.3_f32
    const SubtitleBackdropPadX   = 0.3_f32
    const SubtitleBackdropPadY   = 0.1_f32
}

private func subtitleFontSize(size: SubtitleSize)->u32
{
    switch #complete size
    {
    case .Small:     return 20
    case .Normal:    return 27
    case .Large:     return 36
    case .VeryLarge: return 46
    }
}

// Outlines the backdrop of subtitle `lines`, drawn from `top` and centered on `centerX`.
//
// Each line gets its own box, as wide as its text, and the boxes of consecutive lines meet
// halfway across the gap between them. The whole block is one contour, so a translucent fill
// covers every pixel once: separate boxes would darken the band where they overlap or touch.
private func subtitleBackdrop(lines: [..] const string, font: *Font, centerX, top: f32)->LinePath
{
    let padX    = Math.round(cast(f32, font.size) * SubtitleBackdropPadX)
    let padY    = Math.round(cast(f32, font.size) * SubtitleBackdropPadY)
    let advance = font.height + SubtitleLineGap

    var rows: Array!{f32}
    rows.add(top - padY)
    for index in 1 until lines.count
    {
        rows.add(Math.round(top + cast(f32, index) * advance - SubtitleLineGap * 0.5))
    }

    rows.add(Math.round(top + cast(f32, lines.count - 1) * advance + font.height + padY))

    var lefts:  Array!{f32}
    var rights: Array!{f32}
    for line in lines
    {
        let width = Painter.measureString(line, font).width
        let left  = Math.floor(centerX - width * 0.5) - padX
        lefts.add(left)
        rights.add(left + width + 2 * padX)
    }

    var result: #returntype
    result.start(rights[0], rows[0])
    for index in lines.count
    {
        result.lineTo(rights[index], rows[index])
        result.lineTo(rights[index], rows[index + 1])
    }

    for index in reversed(lines.count)
    {
        result.lineTo(lefts[index], rows[index + 1])
        result.lineTo(lefts[index], rows[index])
    }

    result.close()
    return result
}

// Draws `text` in `color` at the eight positions `offset` pixels around (`x`, `y`).
//
// Painted under the text itself, the ring is a keyline that keeps the text legible over both
// bright and dark pictures.
private func drawStringKeyline(painter: *Painter, x, y: f32, text: string, font: *Font, color: Color, offset: f32)
{
    for row in 3
    {
        for column in 3 where row != 1 or column != 1
        {
            painter.drawString(x + (cast(f32, column) - 1) * offset, y + (cast(f32, row) - 1) * offset, text, font, color)
        }
    }
}

// Returns the place of the canvas a subtitle picture was drawn on, for a film shown in `film`.
//
// A canvas of standard definition covers the film whatever the shape of its pixels. A larger one has
// square pixels, and shares its center with a film whose black borders were cut off.
func subtitleCanvasPlace(film: Math.Rectangle, width, height: s32)->Math.Rectangle
{
    const MaxStandardWidth = 720
    if width <= MaxStandardWidth
    {
        return film
    }

    let scale       = Math.max(film.width / width, film.height / height)
    let shownWidth  = width * scale
    let shownHeight = height * scale
    return {film.horzCenter() - shownWidth * 0.5, film.vertCenter() - shownHeight * 0.5, shownWidth, shownHeight}
}

// Timed text, or a subtitle stored as a picture, painted over the film without taking part in input
// or layout.
struct SubtitleOverlay
{
    using wnd: Wnd

    text:     String
    sidecars: Array!{*Subtitle.Track}
    bottomObstruction: f32

    film:     maybe *ImageView     // Where the film is shown, whose place a subtitle picture shares.
    picture:  Subtitle.Picture
    textures: Array!{Texture}     // One for each part of the picture, once painted.
}

private impl IWnd for SubtitleOverlay
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        for track in .sidecars
        {
            Subtitle.Track.destroy(track)
        }

        .sidecars.clear()
        .releaseTextures()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        .paintPicture(evt.paintContext)
        if .text.isEmpty()
        {
            return
        }

        let painter = evt.paintContext.painter
        let rect    = .clientRect()
        let font    = unwrap .font().regular
        let lines   = Tokenize.splitLines(.text)
        if lines.isEmpty()
        {
            return
        }

        let height = cast(f32, lines.count) * font.height + cast(f32, lines.count - 1) * SubtitleLineGap
        let inset  = Math.max(24_f32, rect.height * 0.06)
        var y: f32
        switch g_SubtitleSettings.position
        {
        case .Bottom: y = rect.height - Math.max(inset, .bottomObstruction) - height
        case .Center: y = (rect.height - height) * 0.5
        case .Top:    y = inset
        }

        y = Math.floor(Math.max(y, 0))

        // The outline and the shadow come from the glyph distance field: they keep their
        // proportions at every size and stay round, where copies of the text offset by a few
        // pixels thin to a hairline on large text and leave notches between their directions.
        let ink = g_SubtitleSettings.color == .Yellow ? Color.fromArgb(0xFFFFE66D) : Color.fromArgb(Argb.White)
        var effect: TextEffect
        painter.setAntialiased(true)
        switch #complete g_SubtitleSettings.effect
        {
        case .Outline:
            effect.outlineWidth = SubtitleOutlineWidth
            effect.outlineColor = Color.fromArgb(SubtitleEdgeColor)

        case .Shadow:
            let offset = Math.round(cast(f32, font.size) * SubtitleShadowOffset)
            effect.shadowColor    = Color.fromArgb(SubtitleEdgeColor)
            effect.shadowOffset   = Math.Point{offset, offset}
            effect.shadowDilate   = SubtitleShadowDilate
            effect.shadowSoftness = SubtitleShadowSoftness

        case .Background:
            var backdrop = subtitleBackdrop(lines.toSlice(), font, rect.horzCenter(), y)
            painter.fillPolygon(ref backdrop, Color.fromArgb(SubtitleBackdropColor))

        case .None:
            break
        }

        for line in lines
        {
            let width = Painter.measureString(line, font).width
            painter.drawString(Math.floor(rect.horzCenter() - width * 0.5), y, line, font, ink, effect)
            y += font.height + SubtitleLineGap
        }
    }
}

impl SubtitleOverlay
{
    // Paints the subtitle picture where the author put it on the film, or higher when the transport
    // would cover it.
    private mtd paintPicture(context: *PaintContext)
    {
        if not .film or
           .picture.parts.isEmpty() or
           .picture.canvasWidth <= 0 or
           .picture.canvasHeight <= 0
        {
            return
        }

        if .textures.isEmpty()
        {
            for ref part in .picture.parts
            {
                .textures.add(context.renderer.addImage(part.image))
            }
        }

        let place  = subtitleCanvasPlace(.film.contentRect(), .picture.canvasWidth, .picture.canvasHeight)
        let scaleX = place.width / .picture.canvasWidth
        let scaleY = place.height / .picture.canvasHeight
        var bottom = 0_f32
        for ref part in .picture.parts
        {
            bottom = Math.max(bottom, place.y + (part.y + part.image.height) * scaleY)
        }

        let lift = Math.max(bottom - (.clientRect().height - .bottomObstruction), 0)
        context.painter.setInterpolationMode(.Linear)
        for ref part, index in .picture.parts
        {
            context.painter.drawTexture(place.x + part.x * scaleX,
                                        place.y + part.y * scaleY - lift,
                                        part.image.width * scaleX,
                                        part.image.height * scaleY,
                                        .textures[index])
        }
    }

    private mtd releaseTextures()
    {
        for index in .textures.count
        {
            .app().renderer.removeTexture(ref .textures[index])
        }

        .textures.clear()
    }

    // Shows a subtitle picture in place of the last one, or nothing when it has no part.
    mtd setPicture(picture: #move Subtitle.Picture)
    {
        if .picture.parts.isEmpty() and picture.parts.isEmpty()
        {
            return
        }

        .releaseTextures()
        .picture = #move picture
        .invalidate()
    }

    func create(parent: *Wnd)->*SubtitleOverlay
        where ends parent
    {
        with let result = Wnd.create!{SubtitleOverlay}(parent, "scope.video.subtitle")
        {
            .dockStyle       = .Center
            .wndFlags        |= .TopMost | .Disabled
            .backgroundStyle = .Transparent
            .applySettings()
        }

        return result
    }

    mtd applySettings()
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        // Only a distance-field font carries the outline and the shadow; the other effects keep
        // the crisper bitmap glyphs an automatic font draws at small sizes.
        let size = subtitleFontSize(g_SubtitleSettings.size)
        let mode = g_SubtitleSettings.effect == .Outline or g_SubtitleSettings.effect == .Shadow ? FontRenderMode.Msdf : .Auto
        let font = g_SubtitleSettings.font == .Monospace ? .theme().createDefaultFontFs(size, .Bold, mode) : .theme().createDefaultFont(size, .Bold, mode)
        .style.setFont(font, .Regular)
        .invalidate()
    }

    mtd setSubtitle(text: string)
    {
        if .text == text
        {
            return
        }

        .text.clear()
        .text += text
        .invalidate()
    }

    mtd setBottomObstruction(height: f32)
    {
        if .bottomObstruction == height
        {
            return
        }

        .bottomObstruction = height
        .invalidate()
    }
}

// Briefly reports a relative timeline jump over the picture itself.
//
// The Voltage mark carries an Ink keyline rather than a tile, so it remains legible over both
// bright and dark frames without covering the picture. Presentation transforms move the complete
// sign in the direction of travel without disturbing layout or hit testing.
struct SeekOverlay
{
    using wnd: Wnd

    text:       String
    direction:  s32
    fontReady:  bool
    timer:      maybe *Timer
    offsetAni:  AnimationHandle
    scaleAni:   AnimationHandle
    opacityAni: AnimationHandle
}

private impl IWnd for SeekOverlay
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter  = evt.paintContext.painter
        let rect     = .clientRect()
        let font     = unwrap .font().regular
        let textSize = Painter.measureString(.text, font)
        let textX    = Math.floor(rect.horzCenter() - textSize.width * 0.5)
        let textY    = Math.floor(rect.vertCenter() - font.height * 0.5)

        painter.setAntialiased(true)
        drawStringKeyline(painter, textX, textY, .text, font, Ink, 1)
        painter.drawString(textX, textY, .text, font, Voltage)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .timer
        {
            evt.accepted = false
            return
        }

        .stopTimer(ref .timer)
        .hide()
        .resetPresentation()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .timer)
    }
}

impl SeekOverlay
{
    func create(parent: *Wnd)->*SeekOverlay
        where ends parent.children
    {
        with let result = Wnd.create!{SeekOverlay}(parent, "scope.video.seek", {0, 0, SeekOverlaySize.x, SeekOverlaySize.y})
        {
            .wndFlags        |= .TopMost | .Disabled
            .backgroundStyle = .Transparent
            .hide()
        }

        return result
    }

    // Restarts the feedback for one signed jump in seconds.
    mtd showSeek(seconds: f64)
    {
        if seconds == 0
        {
            return
        }

        let animator = ref .app().animator
        if animator.isActive(.offsetAni)
        {
            animator.cancel(.offsetAni)
        }

        if animator.isActive(.scaleAni)
        {
            animator.cancel(.scaleAni)
        }

        if animator.isActive(.opacityAni)
        {
            animator.cancel(.opacityAni)
        }

        .stopTimer(ref .timer)

        .direction = seconds < 0 ? -1 : 1
        .text      = Format.toString(seconds < 0 ? "-%" : "+%", cast(u64, Math.round(Math.abs(seconds))))
        if not .fontReady
        {
            .style.setFont(.theme().createDefaultFont(24, .Bold), .Regular)
            .fontReady = true
        }

        let rect = .parent!.clientRect()
        let size = .preferredSize
        let x    = Math.floor((rect.width - size.x) * 0.5)
        let y    = Math.floor(Math.clamp((rect.height - size.y) * 0.5 + SeekOverlayOffsetY, 0, Math.max(rect.height - size.y, 0)))
        .setPosition(Math.Rectangle{x, y, size.x, size.y}, computeLayout: false)
        .resetPresentation()
        .show()
        .bringToFront()
        .timer = .addTimer(SeekOverlayLifetime)

        // Reduced motion keeps the information but removes its travel and zoom.
        if .app().isReducedMotion()
        {
            return
        }

        let direction = cast(f32, .direction)
        .setPresentationOffset(Math.Point{-10 * direction, 0})
        .setPresentationScale({0.9, 0.9})

        .offsetAni  = animator.animatePoint(me, AnimationChannel.from("scope.VideoSeek.Offset"), Math.Point{-10 * direction, 0}, Math.Point{14 * direction, 0}, func(wnd, value) { wnd.setPresentationOffset(value) }, {duration: 600_ms, easing: .EaseOut})
        .scaleAni   = animator.animatePoint(me, AnimationChannel.from("scope.VideoSeek.Scale"), {0.9, 0.9}, {1, 1}, func(wnd, value) { wnd.setPresentationScale(value) }, {duration: 180_ms, easing: .EaseOut})
        .opacityAni = animator.animateF32(me, AnimationChannel.from("scope.VideoSeek.Opacity"), 1, 0, func(wnd, value) { wnd.setPresentationOpacity(value) }, {delay: 350_ms, duration: 250_ms, easing: .EaseIn})
    }
}
