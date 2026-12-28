#global internal
#global namespace Viewers.Pptx

using Core, Pixel

private const PictureLongestSide = 2048.0_f64
private const PicturePngLimit    = 2 * 1024 * 1024_u64

// A picture or picture fill drawn into one bitmap, in slide pixels.
struct BakedPicture
{
    data:   String     // Base64 of the PNG.
    bounds: Math.Rectangle
}

// The size of an encoded bitmap in 96 dpi pixels, or zero when it cannot be read.
private func intrinsicSize(bytes: [..] const u8, mediaType: string)->Math.Vector2
{
    var decoder: ImageFileDecoder
    switch mediaType
    {
    case "image/png":  decoder = ImageCodecs.pngDecoder()
    case "image/jpeg": decoder = ImageCodecs.jpgDecoder()
    case "image/gif":  decoder = ImageCodecs.gifDecoder()
    case "image/webp": decoder = ImageCodecs.webpDecoder()
    default: return {}
    }

    var options = DecodeOptions{decodePixels: false}
    options.maxInputBytes   = 2 * 1024 * 1024
    options.maxPixels       = 16 * 1024 * 1024
    options.maxDecodedBytes = 64 * 1024 * 1024
    let image = catch decoder.decode(bytes, options) { return {} }
    return {cast(f32, image.width), cast(f32, image.height)}
}

// The outline of a picture frame at the origin, as an SVG path.
private func framePath(shape: *const SlideShape, w, h: f64)->String
{
    if shape.vector
    {
        var result: String
        let outline = shape.geometry()
        for ref path in outline.paths where path.fill != .None
        {
            result += path.svgData({})
        }

        return result
    }

    if shape.ellipse
    {
        return Format.toString("M0 %{f3}A%{f3} %{f3} 0 1 0 %{f3} %{f3}A%{f3} %{f3} 0 1 0 0 %{f3}Z", h / 2, w / 2, h / 2, w, h / 2, w / 2, h / 2, h / 2)
    }

    if shape.diamond
    {
        return Format.toString("M%{f3} 0L%{f3} %{f3}L%{f3} %{f3}L0 %{f3}Z", w / 2, w, h / 2, w / 2, h, h / 2)
    }

    if shape.triangle
    {
        return Format.toString("M%{f3} 0L%{f3} %{f3}L0 %{f3}Z", w / 2, w, h, h)
    }

    if shape.round or shape.roundFull
    {
        let r = Math.min(w, h) * (shape.roundFull ? 0.5 : 0.16667)
        return Format.toString("M%{f3} 0H%{f3}A%{f3} %{f3} 0 0 1 %{f3} %{f3}V%{f3}A%{f3} %{f3} 0 0 1 %{f3} %{f3}H%{f3}A%{f3} %{f3} 0 0 1 0 %{f3}V%{f3}A%{f3} %{f3} 0 0 1 %{f3} 0Z",
                               r,
                               w - r,
                               r,
                               r,
                               w,
                               r,
                               h - r,
                               r,
                               r,
                               w - r,
                               h,
                               r,
                               r,
                               r,
                               h - r,
                               r,
                               r,
                               r,
                               r,
                               r,
                               r)
    }

    return Format.toString("M0 0H%{f3}V%{f3}H0Z", w, h)
}

impl SlideShape
{
    // Draws the picture or picture fill with the effects HtmlView cannot paint: rotation, flips,
    // translucency, a non-rectangular frame, tiling, padded crops and the outline. A picture becomes one
    // bitmap over the bounds of its turned frame; a filled shape keeps its box and gets the fill bitmap.
    mtd bakePicture(images: *Package.ImageCatalog)
    {
        if not .hasPictureFill() or not .positioned or .bounds.width < 1 or .bounds.height < 1
        {
            return
        }

        let negative = .blipCrop.x < 0 or .blipCrop.y < 0 or .blipCrop.z < 0 or .blipCrop.w < 0
        let shaped   = .vector or .ellipse or .round or .roundFull or .diamond or .triangle
        let outlined = .picture and not .line.isEmpty()
        let turned   = .rotation != 0 or .flipHorizontal or .flipVertical
        if .picture and
           not (negative or
                shaped or
                outlined or
                turned or
                .blipAlpha < 1 or
                not .svgId.isEmpty() or
                .blipTile)
        {
            return
        }

        let baked = catch .renderPicture(images)
        {
            return
        }
        if .picture
        {
            .html = Format.toString("<img width=\"%{f0}\" height=\"%{f0}\" style=\"max-width:100%%;height:auto\" alt=\"\" src=\"data:image/png;base64,%\">",
                                    baked.bounds.width,
                                    baked.bounds.height,
                                    baked.data)
            .bounds         = baked.bounds
            .rotation       = 0
            .flipHorizontal = false
            .flipVertical   = false
            .cropLeft       = 0
            .cropTop        = 0
            .cropRight      = 0
            .cropBottom     = 0
            .line.clear()
            .lineWidth = 0
            .ellipse   = false
            .round     = false
            .roundFull = false
            .diamond   = false
            .triangle  = false
            .vector    = false
        }
        else
        {
            .fillImage = baked.data
        }
    }

    private mtd const renderPicture(images: *Package.ImageCatalog)->BakedPicture fail
    {
        var result:    #returntype
        var mediaType: string = ""
        var natural:   Math.Vector2
        var main:      Array!{u8}
        if .patternTile.isEmpty()
        {
            main = images.encoded(.blipId.toString(), ref mediaType, ref natural)
        }
        else
        {
            main      = .patternTile
            mediaType = "image/png"
            natural   = {cast(f32, PatternTileSize), cast(f32, PatternTileSize)}
        }

        var dataUri: String
        let w = cast(f64, .bounds.width)
        let h = cast(f64, .bounds.height)
        if not .svgId.isEmpty()
        {
            var vectorType: string = ""
            let vector = images.encoded(.svgId.toString(), ref vectorType)
            if vectorType == "image/svg+xml" and vector.count
            {
                let drawing = try Svg.Drawing.parse(cast(string, vector.toSlice()))
                let raster  = drawing.rasterize(cast(s32, Math.clamp(w * 2, 1.0, PictureLongestSide)),
                                                cast(s32, Math.clamp(h * 2, 1.0, PictureLongestSide)),
                                                2)
                if raster.isValid()
                {
                    var png = try Png.encode(raster)
                    png.makeLinear()
                    let bytes = unwrap png.toSlice()
                    if bytes.count <= PicturePngLimit
                    {
                        dataUri = Format.toString("data:image/png;base64,%", Base64.encode(bytes))
                        natural = {cast(f32, w), cast(f32, h)}
                    }
                }
            }
        }

        if dataUri.isEmpty()
        {
            if not main.count
            {
                fail Errors.UnsupportedFormatError{texts().err_Invalid}
            }

            if natural.x <= 0
            {
                natural = intrinsicSize(main.toSlice(), mediaType)
            }

            dataUri = Format.toString("data:%;base64,%", mediaType, Base64.encode(main.toSlice()))
        }

        // The turned frame's bounds: the box that holds the frame and half its outline on every side.
        let lineWidth = .picture and not .line.isEmpty() and Package.isRgbHex(.line.toString()) ? cast(f64, .lineWidth) : 0.0
        let radians   = cast(f64, .picture ? .rotation : 0) * 3.14159265358979 / 180
        let cosine    = Math.abs(Math.cos(radians))
        let sine      = Math.abs(Math.sin(radians))
        let outerW    = w + lineWidth
        let outerH    = h + lineWidth
        let boxW      = .picture ? outerW * cosine + outerH * sine : w
        let boxH      = .picture ? outerW * sine + outerH * cosine : h
        let scale     = Math.min(2.0, PictureLongestSide / Math.max(boxW, boxH))
        let pixelW    = cast(s32, Math.max(Math.round(boxW * scale), 1))
        let pixelH    = cast(s32, Math.max(Math.round(boxH * scale), 1))
        result.bounds = {cast(f32, cast(f64, .bounds.x) + w / 2 - boxW / 2), cast(f32, cast(f64, .bounds.y) + h / 2 - boxH / 2), cast(f32, boxW), cast(f32, boxH)}

        var source: String = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%{f3}\" height=\"%{f3}\" viewBox=\"0 0 %{f3} %{f3}\">", boxW, boxH, boxW, boxH)
        let path = framePath(me, w, h)
        source += Format.toString("<defs><clipPath id=\"frame\"><path d=\"%\"/></clipPath>", path)

        let opacity = .blipAlpha < 1 ? Format.toString(" opacity=\"%{f4}\"", .blipAlpha) : String{}
        var content: String
        if .blipTile
        {
            // A tile is the picture at its own size times the scale, offset from the frame's alignment point.
            let tileW   = Math.max(cast(f64, natural.x) * cast(f64, .tileScale.x), 1.0)
            let tileH   = Math.max(cast(f64, natural.y) * cast(f64, .tileScale.y), 1.0)
            let mirrorX = .tileFlip == "x" or .tileFlip == "xy"
            let mirrorY = .tileFlip == "y" or .tileFlip == "xy"
            let align   = .tileAlign.toString()
            var originX = 0.0_f64
            var originY = 0.0_f64
            if align == "ctr" or align == "t" or align == "b"
            {
                originX = (w - tileW) / 2
            }
            else if align == "r" or align == "tr" or align == "br"
            {
                originX = w - tileW
            }

            if align == "ctr" or align == "l" or align == "r"
            {
                originY = (h - tileH) / 2
            }
            else if align == "b" or align == "bl" or align == "br"
            {
                originY = h - tileH
            }

            originX += cast(f64, .tileOffset.x)
            originY += cast(f64, .tileOffset.y)
            let cellW = mirrorX ? tileW * 2 : tileW
            let cellH = mirrorY ? tileH * 2 : tileH

            let firstColumn = cast(s64, Math.floor(-originX / cellW))
            let firstRow    = cast(s64, Math.floor(-originY / cellH))
            let columns     = cast(s64, Math.ceil(w / cellW)) + 2
            let rows        = cast(s64, Math.ceil(h / cellH)) + 2
            if columns * rows * (mirrorX ? 2 : 1) * (mirrorY ? 2 : 1) > 1500
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }

            // Every copy is one image; a mirrored copy sits in a group that flips it about its own cell edge.
            content = Format.toString("<g%>", opacity)
            for row in 0 until rows
            {
                for column in 0 until columns
                {
                    let cellX = originX + cast(f64, firstColumn + cast(s64, column)) * cellW
                    let cellY = originY + cast(f64, firstRow + cast(s64, row)) * cellH
                    for copyX in 0 until (mirrorX ? 2 : 1)
                    {
                        for copyY in 0 until (mirrorY ? 2 : 1)
                        {
                            let flipX = copyX == 1
                            let flipY = copyY == 1
                            content += Format.toString("<g transform=\"translate(%{f3},%{f3}) scale(%,%)\"><image preserveAspectRatio=\"none\" x=\"0\" y=\"0\" width=\"%{f3}\" height=\"%{f3}\" href=\"%\"/></g>",
                                                       cellX + (flipX ? tileW * 2 : tileW * 0.0),
                                                       cellY + (flipY ? tileH * 2 : tileH * 0.0),
                                                       flipX ? -1 : 1,
                                                       flipY ? -1 : 1,
                                                       tileW,
                                                       tileH,
                                                       dataUri)
                        }
                    }
                }
            }

            content += "</g>"
        }
        else
        {
            // The visible part of the picture fills the frame, inset by `fillRect`, and a crop shifts the whole picture.
            // Impress paints a shape's picture fill whole over the frame: it ignores the crop and the insets.
            let crop  = .picture ? .blipCrop : Math.Vector4{}
            let inset = .picture ? .fillRect : Math.Vector4{}
            let cropW = 1.0 - cast(f64, crop.x) - cast(f64, crop.z)
            let cropH = 1.0 - cast(f64, crop.y) - cast(f64, crop.w)
            if cropW <= 0.01 or cropH <= 0.01
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            let areaX  = w * cast(f64, inset.x)
            let areaY  = h * cast(f64, inset.y)
            let areaW  = w * (1.0 - cast(f64, inset.x) - cast(f64, inset.z))
            let areaH  = h * (1.0 - cast(f64, inset.y) - cast(f64, inset.w))
            let imageW = areaW / cropW
            let imageH = areaH / cropH
            content = Format.toString("<image preserveAspectRatio=\"none\" x=\"%{f3}\" y=\"%{f3}\" width=\"%{f3}\" height=\"%{f3}\"% href=\"%\"/>",
                                      areaX - cast(f64, crop.x) * imageW,
                                      areaY - cast(f64, crop.y) * imageH,
                                      imageW,
                                      imageH,
                                      opacity,
                                      dataUri)
        }

        source += "</defs>"
        if .picture
        {
            source += Format.toString("<g transform=\"translate(%{f3},%{f3}) rotate(%{f3}) scale(%,%) translate(%{f3},%{f3})\">",
                                      boxW / 2,
                                      boxH / 2,
                                      .rotation,
                                      .flipHorizontal ? -1 : 1,
                                      .flipVertical ? -1 : 1,
                                      -w / 2,
                                      -h / 2)
        }
        else
        {
            source += "<g>"
        }

        source += "<g clip-path=\"url(#frame)\">"
        source += content
        source += "</g>"
        if lineWidth > 0
        {
            source += Format.toString("<path d=\"%\" fill=\"none\" stroke=\"#%\" stroke-width=\"%{f3}\"", path, .line, lineWidth)
            if .dashRatios.count and .lineStyle != "solid"
            {
                source += " stroke-dasharray=\""
                for ratio, index in .dashRatios
                {
                    source += Format.toString("%{f3}%", ratio * cast(f32, lineWidth), index + 1 < .dashRatios.count ? "," : "")
                }

                source += "\""
            }

            source += "/>"
        }

        source += "</g></svg>"
        let drawing = try Svg.Drawing.parse(source)
        let raster  = drawing.rasterize(pixelW, pixelH, 2)
        if not raster.isValid()
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        var png = try Png.encode(raster)
        png.makeLinear()
        let bytes = unwrap png.toSlice()
        if bytes.count > PicturePngLimit
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        result.data = Base64.encode(bytes)
        return result
    }
}

impl SlideShape
{
    // Draws a rectangular callout, the body and its pointer, into one bitmap that may extend beyond the box.
    mtd bakeCallout()
    {
        if not .wedgeRectCallout or
           .vector or
           .fill.isEmpty() or
           not .positioned or
           .bounds.width < 1 or
           .bounds.height < 1
        {
            return
        }

        let w            = cast(f64, .bounds.width)
        let h            = cast(f64, .bounds.height)
        let dx           = w * cast(f64, .calloutAdjust.x) / 100000
        let dy           = h * cast(f64, .calloutAdjust.y) / 100000
        let tipX         = w / 2 + dx
        let tipY         = h / 2 + dy
        let verticalTail = Math.abs(dy) > Math.abs(dx * h / w)

        // The pointer base spans 7/12 to 10/12 of the near edge when the tip lies past the centre, 2/12 to 5/12 otherwise.
        let nearX1 = w * (dx > 0 ? 7.0 : 2.0) / 12
        let nearX2 = w * (dx > 0 ? 10.0 : 5.0) / 12
        let nearY1 = h * (dy > 0 ? 7.0 : 2.0) / 12
        let nearY2 = h * (dy > 0 ? 10.0 : 5.0) / 12
        var path   = String{}
        path += "M0 0"
        if verticalTail and dy < 0
        {
            path += Format.toString("L%{f3} 0L%{f3} %{f3}L%{f3} 0", nearX1, tipX, tipY, nearX2)
        }

        path += Format.toString("L%{f3} 0", w)
        if not verticalTail and dx > 0
        {
            path += Format.toString("L%{f3} %{f3}L%{f3} %{f3}L%{f3} %{f3}", w, nearY1, tipX, tipY, w, nearY2)
        }

        path += Format.toString("L%{f3} %{f3}", w, h)
        if verticalTail and dy > 0
        {
            path += Format.toString("L%{f3} %{f3}L%{f3} %{f3}L%{f3} %{f3}", nearX2, h, tipX, tipY, nearX1, h)
        }

        path += Format.toString("L0 %{f3}", h)
        if not verticalTail and dx < 0
        {
            path += Format.toString("L0 %{f3}L%{f3} %{f3}L0 %{f3}", nearY2, tipX, tipY, nearY1)
        }

        path += "Z"

        let line   = cast(f64, .line.isEmpty() ? 0.0_f32 : .lineWidth)
        let margin = Math.ceil(line / 2) + 1
        let left   = Math.min(0.0, tipX) - margin
        let top    = Math.min(0.0, tipY) - margin
        let right  = Math.max(w, tipX) + margin
        let bottom = Math.max(h, tipY) + margin
        let boxW   = right - left
        let boxH   = bottom - top
        if boxW > PictureLongestSide or boxH > PictureLongestSide
        {
            return
        }

        var source = String{}
        source += Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%{f3}\" height=\"%{f3}\" viewBox=\"0 0 %{f3} %{f3}\">", boxW, boxH, boxW, boxH)
        source += Format.toString("<path transform=\"translate(%{f3},%{f3})\" d=\"%\" fill=\"#%\"%", -left, -top, path, .fill, .fillAlpha < 1 ? Format.toString(" fill-opacity=\"%{f3}\"", .fillAlpha) : String{})
        if not .line.isEmpty()
        {
            source += Format.toString(" stroke=\"#%\" stroke-width=\"%{f3}\" stroke-linejoin=\"miter\"", .line, line)
        }

        source += "/></svg>"
        let drawing = catch Svg.Drawing.parse(source)
        {
            return
        }
        let raster  = drawing.rasterize(cast(s32, Math.ceil(boxW * 2)), cast(s32, Math.ceil(boxH * 2)), 2)
        if not raster.isValid()
        {
            return
        }

        var png = catch Png.encode(raster)
        {
            return
        }
        png.makeLinear()
        let bytes = unwrap png.toSlice()
        if bytes.count > PicturePngLimit
        {
            return
        }

        .calloutImage  = Base64.encode(bytes)
        .calloutBounds = {cast(f32, left), cast(f32, top), cast(f32, boxW), cast(f32, boxH)}
    }
}
