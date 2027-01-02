#global internal

using Core, Gui, Pixel

func pictureModeTitle(mode: PictureComparisonMode)->string
{
    let text = appStrings()
    switch #complete mode
    {
    case .SideBySide: return text.scene_SideBySide
    case .Curtain:    return text.scene_Curtain
    case .OnionSkin:  return text.scene_OnionSkin
    case .Difference: return text.scene_Difference
    case .Flip:       return text.scene_Flip
    }
}

struct ComparedDrawing
{
    source:   maybe *ImageView
    overview: Texture
    pixels:   maybe *const u8
    image:    Image
    texture:  Texture
}

impl SceneComparison
{
    mtd clearComparedDrawings()
    {
        for ref vector in .vectors
        {
            .app().renderer.removeTexture(ref vector.texture)
            deref vector = {}
        }
    }

    private mtd comparisonTexture(side: u64, view: *ImageView)->Texture
    {
        let raster = view.presentationTexture()
        let cached = ref .vectors[side]
        if let picture = view.picture()
        {
            if not raster.isValid() or (raster.width == picture.width and raster.height == picture.height)
            {
                return raster
            }

            // Pixel alignment in comparison uses the full source grid.
            if cached.source != view or
               cached.overview.handle != raster.handle or
               cached.pixels != picture.pixels.buffer or
               not cached.texture.isValid()
            {
                .app().renderer.removeTexture(ref cached.texture)
                cached.source   = view
                cached.overview = raster
                cached.pixels   = picture.pixels.buffer
                cached.image    = {}
                cached.texture  = .app().renderer.addImage(deref picture)
            }

            return cached.texture.isValid() ? cached.texture : raster
        }

        if cached.source != view or
           cached.overview.handle != raster.handle or
           not cached.image.isValid()
        {
            var image: Image
            if view.hasPicture()
            {
                image = #move catch view.readPicture() orelse Image{}
            }
            else
            {
                image = view.rasterizeDrawing(2048)
            }

            if not image.isValid()
            {
                return raster
            }

            .app().renderer.removeTexture(ref cached.texture)
            cached.source   = view
            cached.overview = raster
            cached.pixels   = null
            cached.texture  = .app().renderer.addImage(image)
            cached.image    = #move image
        }

        return cached.texture.isValid() ? cached.texture : raster
    }

    private mtd comparisonImage(side: u64, view: *ImageView)->maybe *const Image
    {
        if let image = view.picture()
        {
            return image
        }

        let vector = ref .vectors[side]
        return vector.source == view and vector.image.isValid() ? ref vector.image : null
    }

    mtd paintPictures(painter: *Painter, area: Math.Rectangle)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let left   = .pictureView(0)
        let right  = .pictureView(1)
        let colors = .themeColors()
        let footer = Math.Rectangle{area.x, area.bottom() - FooterHeight, area.width, FooterHeight}
        let top    = area.y + ViewerWorkspace.ViewTitleHeight
        let body   = Math.Rectangle{area.x, top, area.width, Math.max(footer.y - top, 0)}
        painter.fillRect({area.x, area.y, area.width, ViewerWorkspace.ViewTitleHeight}, colors.ground)
        painter.fillRect(body, Color.fromArgb(Argb.Black))
        painter.fillRect(footer, colors.ground)
        if not left or not right
        {
            return
        }

        let pictures = [.comparisonTexture(0, left), .comparisonTexture(1, right)]
        if not pictures[0].isValid() or not pictures[1].isValid()
        {
            return
        }

        var bounds: [2] Math.Rectangle
        for side in 2
        {
            let viewport = .mode == .SideBySide ?
                           Math.Rectangle{body.x + cast(f32, side) * body.width / 2, body.y, body.width / 2, body.height} : body
            bounds[side] = .pictureBounds(viewport, pictures[side], pictures[1 - side], side)
        }

        painter.pushClippingRect(body)
        switch #complete .mode
        {
        case .SideBySide:
            for side in 2
            {
                painter.pushClippingRect({body.x + cast(f32, side) * body.width / 2, body.y, body.width / 2, body.height})
                painter.drawTexture(bounds[side], pictures[side])
                painter.popClippingRect()
            }

            painter.fillRect(body.horzCenter(), body.y, 1, body.height, colors.line)

        case .Curtain:
            let x = Math.round(body.x + body.width * .separator)
            painter.pushClippingRect({x, body.y, body.right() - x, body.height})
            painter.drawTexture(bounds[1], pictures[1])
            painter.popClippingRect()
            painter.pushClippingRect({body.x, body.y, x - body.x, body.height})
            painter.drawTexture(bounds[0], pictures[0])
            painter.popClippingRect()
            painter.fillRect(x, body.y, 1, body.height, Color.fromArgb(Argb.White))
            painter.fillCircle(x, body.vertCenter(), 12, colors.raised)
            painter.drawCircle(x, body.vertCenter(), 12, colors.arc, 1.5)

        case .OnionSkin:
            painter.drawTexture(bounds[0], pictures[0])
            painter.drawTexture(bounds[1], pictures[1], Color.fromArgb(Argb.White).withAlphaF32(.opacity))

        case .Difference:
            let difference = .pictureDifference(pictures)
            if difference.isValid()
            {
                painter.drawTexture(.pictureBounds(body, difference, difference), difference)
            }
            else if not .diffError.isEmpty()
            {
                painter.drawStringCenter(body.horzCenter(), body.vertCenter(), .diffError,
                                         .theme().createDefaultFontFs(14),
                                         Color.fromArgb(Argb.White).withAlphaF32(0.7))
            }

        case .Flip:
            let side = .shownRight ? 1 : 0
            painter.drawTexture(bounds[side], pictures[side])
        }

        painter.popClippingRect()
        .paintProbe(painter, footer, bounds, left, right)
    }

    private mtd independentRight(side: u64)->bool
    {
        let scene = unwrap .workspace.scene()
        return .mode == .SideBySide and side == 1 and (not scene.linked or not scene.links.framing)
    }

    mtd pictureZoom(side: u64)->f32 => .independentRight(side) ? .rightZoom : .zoom

    mtd changePictureZoom(side: u64, factor: f32)
    {
        let zoom = Math.clamp(.pictureZoom(side) * factor, 0.1, 20)
        if .independentRight(side)
        {
            .rightZoom = zoom
        }
        else
        {
            .zoom = zoom
        }
    }

    mtd synchronizePictureFraming(fromRight: bool)
    {
        if fromRight and .mode == .SideBySide
        {
            .zoom = .rightZoom
            .pan  = .rightPan
        }

        .rightZoom = .zoom
        .rightPan  = .pan
        .refresh()
    }

    private mtd pictureBounds(viewport: Math.Rectangle, image, other: Texture, side = 0_u64)->Math.Rectangle
    {
        let wide   = cast(f32, image.width)
        let high   = cast(f32, image.height)
        let fitW   = .pixelAligned ? cast(f32, Math.max(image.width, other.width)) : wide
        let fitH   = .pixelAligned ? cast(f32, Math.max(image.height, other.height)) : high
        let scale  = Math.min(viewport.width / fitW, viewport.height / fitH) * .pictureZoom(side)
        let pan    = .independentRight(side) ? .rightPan : .pan
        let width  = wide * scale
        let height = high * scale
        return {viewport.horzCenter() - width / 2 + pan.x * viewport.width,
                viewport.vertCenter() - height / 2 + pan.y * viewport.height, width, height}
    }

    private mtd paintProbe(painter: *Painter, footer: Math.Rectangle, bounds: [2] Math.Rectangle, left, right: *ImageView)
    {
        let a = .comparisonImage(0, left)
        let b = .comparisonImage(1, right)
        if not a or not b
        {
            return
        }

        var line: String
        let sideBySide = .mode == .SideBySide
        let side       = sideBySide and .pointer.x >= footer.horzCenter() ? 1 : 0
        var pointA     = .pointer
        var pointB     = .pointer
        if sideBySide
        {
            if side == 0
            {
                pointB.x += footer.width * 0.5
            }
            else
            {
                pointA.x -= footer.width * 0.5
            }
        }

        if bounds[0].contains(pointA) and bounds[1].contains(pointB)
        {
            let first  = probePixel(a, bounds[0], pointA)
            let second = probePixel(b, bounds[1], pointB)
            line = Format.toString("A % % % · B % % %", first.r, first.g, first.b, second.r, second.g, second.b)
        }
        else if .mode == .Difference and (a.width != b.width or a.height != b.height)
        {
            // Away from the pictures, the footer says why parts of the difference are marked.
            line = Format.toString(appStrings().scene_DifferenceSizes, a.width, a.height, b.width, b.height)
        }

        if line.isEmpty()
        {
            return
        }

        let font  = .theme().createDefaultFontFs(12)
        let inset = .themeMetrics().floating_Inset
        let leftX = footer.x + inset
        painter.pushClippingRect({leftX, footer.y, Math.max(0, .modeButton.position.x - inset - leftX), footer.height})
        painter.drawString(leftX, font.opticalLineTop(footer.vertCenter()), line, font, .themeColors().softText)
        painter.popClippingRect()
    }

    private mtd pictureDifference(sources: [2] Texture)->Texture
    {
        var frames: [2] u64
        let scene = unwrap .workspace.scene()
        for side in 2
        {
            if scene.views[side].document?.currentView is Viewers.Film.Panel as film
            {
                frames[side] = film.frameIndex
            }
        }

        if (.diffTexture.isValid() or not .diffError.isEmpty()) and
           .diffSources == sources and
           .diffFrames == frames and
           .diffAligned == .pixelAligned
        {
            return .diffTexture
        }

        let renderer = .app().renderer
        renderer.removeTexture(ref .diffTexture)
        .diffError.clear()
        .diffSources = sources
        .diffFrames  = frames
        .diffAligned = .pixelAligned

        // The two sources are read back, then the difference lives both as an image and as a texture.
        let width  = Math.max(sources[0].width, sources[1].width)
        let height = Math.max(sources[0].height, sources[1].height)
        let pixels = cast(u64, sources[0].width) * cast(u64, sources[0].height) +
                     cast(u64, sources[1].width) * cast(u64, sources[1].height) +
                     2 * cast(u64, width) * cast(u64, height)
        let budget = .diffBudget ? .diffBudget : Hardware.memoryShare(256 * 1024 * 1024)
        if pixels * 4 > budget
        {
            .diffError = Format.toString(appStrings().scene_DifferenceTooLarge, width, height)
            return {}
        }

        let left  = renderer.readTexturePixels(sources[0], .RGBA8)
        let right = renderer.readTexturePixels(sources[1], .RGBA8)
        if left.isEmpty() or right.isEmpty()
        {
            .diffError = appStrings().scene_DifferenceUnreadable
            return {}
        }

        let area    = Math.Rectangle{0, 0, cast(f32, width), cast(f32, height)}
        let sampleA = differenceBounds(area, sources[0], .pixelAligned)
        let sampleB = differenceBounds(area, sources[1], .pixelAligned)
        var image   = Image.create(width, height, .RGBA8)
        for y in height
        {
            for x in width
            {
                let point = Math.Point{cast(f32, x) + 0.5, cast(f32, y) + 0.5}
                let a     = pictureSample(sources[0], left.toSlice(), sampleA, point)
                let b     = pictureSample(sources[1], right.toSlice(), sampleB, point)
                let index = (cast(u64, y) * cast(u64, width) + cast(u64, x)) * 4
                let color = sampleA.contains(point) != sampleB.contains(point) ? OneSideOnly : differenceColor(a, b)
                image.pixels[index]     = color.r
                image.pixels[index + 1] = color.g
                image.pixels[index + 2] = color.b
                image.pixels[index + 3] = 255
            }
        }

        .diffTexture = renderer.addImage(image)
        if not .diffTexture.isValid()
        {
            .diffError = Format.toString(appStrings().scene_DifferenceTooLarge, width, height)
        }

        return .diffTexture
    }

    mtd picturePointer(evt: *MouseEvent, point: Math.Point)
    {
        .pointer = point
        let body = .clientRect()
        switch evt.kind
        {
        case .Accept:
            evt.accepted = point.y >= .stripInset() and point.y < body.bottom() - FooterHeight

        case .Pressed where evt.button == .Left:
            if point.y < .stripInset() + ViewerWorkspace.ViewTitleHeight
            {
                if .mode != .Flip
                {
                    .workspace.selectView(point.x < body.horzCenter() ? 0 : 1)
                }

                return
            }

            .drag = true
            .captureMouse()
            if .mode == .Curtain
            {
                .separator = Math.clamp(point.x / Math.max(body.width, 1), 0, 1)
            }

            if .mode == .SideBySide
            {
                .workspace.selectView(point.x < body.horzCenter() ? 0 : 1)
            }

        case .Released where .drag:
            .drag = false
            .releaseMouse()

        case .Move:
            if .drag
            {
                if .mode == .Curtain
                {
                    .separator = Math.clamp(point.x / Math.max(body.width, 1), 0, 1)
                }
                else
                {
                    let side   = .workspace.scene()!.active
                    let width  = .mode == .SideBySide ? body.width * 0.5 : body.width
                    let height = body.height - FooterHeight - ViewerWorkspace.ViewTitleHeight - .stripInset()
                    let delta  = Math.Point{evt.delta.x / Math.max(width, 1), evt.delta.y / Math.max(height, 1)}
                    if .independentRight(side)
                    {
                        .rightPan += delta
                    }
                    else
                    {
                        .pan += delta
                    }
                }
            }

        case .Wheel:
            if .mode == .OnionSkin and evt.modifiers.has(.Alt)
            {
                .opacity = Math.clamp(.opacity + (evt.delta.y > 0 ? 0.05 : -0.05), 0, 1)
            }
            else
            {
                let side = .mode == .SideBySide and point.x >= body.horzCenter() ? 1_u64 : 0_u64
                if .mode == .SideBySide
                {
                    .workspace.selectView(side)
                }

                .changePictureZoom(side, evt.delta.y > 0 ? 1.25 : 0.8)
            }

            .refresh()

        default:
            evt.accepted = false
        }

        .invalidate()
    }
}

// Marks the parts of the difference that only one of the two pictures covers.
private const OneSideOnly = Color{r: 96, g: 0, b: 96, a: 255}

private func amplifiedDifference(a, b: u8)->u8 =>
    cast(u8, Math.min(Math.abs(cast(s32, a) - cast(s32, b)) * 4, 255))

// A difference in opacity lifts all three channels, so it shows even where the colors agree. The color
// of a fully transparent pixel is not seen, and does not count.
private func differenceColor(a, b: Color)->Color
{
    if a.a == 0 and b.a == 0
    {
        return {}
    }

    let alpha = amplifiedDifference(a.a, b.a)
    return Color{r: Math.max(amplifiedDifference(a.r, b.r), alpha),
                 g: Math.max(amplifiedDifference(a.g, b.g), alpha),
                 b: Math.max(amplifiedDifference(a.b, b.b), alpha)}
}

private func probePixel(image: *const Image, bounds: Math.Rectangle, point: Math.Point)->Color
{
    let x = cast(s32, cast(f32, image.width) * (point.x - bounds.x) / bounds.width)
    let y = cast(s32, cast(f32, image.height) * (point.y - bounds.y) / bounds.height)
    return image.pixelColor(x, y)
}

private func differenceBounds(area: Math.Rectangle, image: Texture, aligned: bool)->Math.Rectangle
{
    let width  = cast(f32, image.width)
    let height = cast(f32, image.height)
    let scale  = aligned ? 1.0 : Math.min(area.width / width, area.height / height)
    return {area.horzCenter() - width * scale / 2, area.vertCenter() - height * scale / 2, width * scale, height * scale}
}

private func pictureSample(image: Texture, bytes: [..] const u8, bounds: Math.Rectangle, point: Math.Point)->Color
{
    if not bounds.contains(point)
    {
        return {}
    }

    let sx    = cast(u64, cast(f32, image.width) * (point.x - bounds.x) / bounds.width)
    let sy    = cast(u64, cast(f32, image.height) * (point.y - bounds.y) / bounds.height)
    let index = 4 * (sy * cast(u64, image.width) + sx)
    return Color{r: bytes[index], g: bytes[index + 1], b: bytes[index + 2], a: bytes[index + 3]}
}
