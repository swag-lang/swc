#global internal
#global namespace Viewers.Pptx

using Core, Pixel

struct ThemeBackground
{
    color:      String
    picture:    SharedBytes     // The markup of a layer that covers the slide: a picture or a gradient.
    simplified: bool            // The layer leaves out or only approximates part of the saved fill.
}

private struct ThemeBackgroundEntry
{
    part:        String
    index:       u64
    placeholder: String
    colorMap:    String
    fill:        ThemeBackground
}

// Several slides can refer to the same master bitmap. Share its immutable rendered markup.
struct ThemeBackgroundCache
{
    private entries:     Array!{ThemeBackgroundEntry}
    private bytes:       u64
    private directBytes: u64
}

impl ThemeBackgroundCache
{
    mtd resolve(parts: *const Package.PartReader, part, source: string, index: u64, placeholder: string, theme: *const SlideTheme, size: Math.Vector2 = {1280, 720})->ThemeBackground
        where ends .entries
    {
        let map = Format.toString("%/%/%/%", theme.colorMap[0], theme.colorMap[1], theme.colorMap[2], theme.colorMap[3])
        for ref entry in .entries where entry.part == part and
                                        entry.index == index and
                                        entry.placeholder == placeholder and
                                        entry.colorMap == map
        {
            return entry.fill
        }

        const MaxBytes = 8 * 1024 * 1024_u64
        if .entries.count >= 64 or .bytes >= MaxBytes
        {
            return {}
        }

        var next = readThemeBackground(parts, part, source, index, placeholder, theme)
        if next.color.isEmpty() and not next.picture.toSlice().count
        {
            // Gradients, patterns and pictures that are cropped or tiled follow the rules of a direct fill.
            let entry = themeFill(source, index)
            if entry.count
            {
                next = .resolveDirect(parts, part, Format.toString("<p:bgPr>%</p:bgPr>", entry), size, theme, placeholder)
            }
        }

        if next.picture.toSlice().count > MaxBytes - .bytes
        {
            return {}
        }

        .bytes += next.picture.toSlice().count
        .entries.add(ThemeBackgroundEntry{part, index, placeholder, map, next})
        return next
    }

    // Reads the `bgPr` element that `part` states itself. Slides that repeat one picture share its markup.
    mtd resolveDirect(parts: *const Package.PartReader, part, source: string, size: Math.Vector2, theme: *const SlideTheme, placeholder: string = "")->ThemeBackground
        where ends .entries
    {
        let fill = directFill(source)
        switch fill.kind
        {
        case "noFill":
            return {}

        case "solidFill":
            let color = theme.transformedColor(fill.source, linearTintShade: true, placeholder: placeholder)
            return {color: color, simplified: color.isEmpty()}

        case "gradFill":
            let gradient = readDrawingGradient(fill.source, theme, placeholder)
            if gradient.css.isEmpty()
            {
                return {simplified: true}
            }

            return {picture: sharedMarkup(Format.toString("<div style=\"position:absolute;left:0;top:0;width:100vw;height:100vh;background:%;pointer-events:none\"></div>", gradient.css)),
                    simplified: gradient.approximate}

        case "pattFill":
            let html = patternHtml(source, size, theme, placeholder)
            return {picture: sharedMarkup(html), simplified: html.isEmpty()}

        case "blipFill":
            break

        default:
            return {simplified: true}
        }

        var shape  = directPicture(fill.source, size, theme)
        var images = catch slideImageCatalog(parts, part) orelse Package.ImageCatalog{}
        var key: String
        for ref link in images.links where link.id == shape.blipId
        {
            // The relationship name can differ between slides that repeat the same picture.
            key = fill.source
            key.replace(shape.blipId, link.path)
            break
        }

        if key.isEmpty()
        {
            return {simplified: true}
        }

        for ref entry in .entries where entry.part.isEmpty() and entry.placeholder == key
        {
            return entry.fill
        }

        const MaxBytes = 32 * 1024 * 1024_u64
        let html = directPictureHtml(ref shape, ref images)
        if html.isEmpty() or .directBytes + html.count > MaxBytes
        {
            return {simplified: true}
        }

        .directBytes += html.count
        let result = ThemeBackground{picture: sharedMarkup(html), simplified: images.simplified or hasPictureEffects(fill.source)}
        .entries.add(ThemeBackgroundEntry{placeholder: key, fill: result})
        return result
    }
}

// The fill that a `bgPr` element holds, from its content to its closing tag.
private struct DirectFill
{
    kind:   string = ""
    source: string = ""
}

private func directFill(source: string)->DirectFill
{
    var result: #returntype
    var scan    = Package.Scanner.create(source)
    var token:  Package.Token
    var depth   = 0_u32
    var content = 0_u64
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if depth == 1
            {
                for name in ["noFill", "solidFill", "gradFill", "blipFill", "pattFill"] where token.isElement(name)
                {
                    result.kind = name
                }

                content = scan.offset
                if token.empty
                {
                    return result
                }
            }

            depth += token.empty ? 0 : 1
        }
        else if token.kind == .End
        {
            depth -= 1
            if depth == 1
            {
                result.source = source[content until scan.offset]
                return result
            }
        }
    }

    return result
}

// Whether the picture carries an effect that the background leaves out, such as a duotone or a brightness.
private func hasPictureEffects(source: string)->bool
{
    var scan  = Package.Scanner.create(source)
    var token: Package.Token
    var depth = 0_u32
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if depth == 1 and
               not token.isElement("extLst") and
               not token.isElement("alphaModFix") and
               not token.isElement("stretch") and
               not token.isElement("fillRect") and
               (not token.isElement("lum") or token.attribute("bright") or token.attribute("contrast"))
            {
                return true
            }

            depth += token.empty ? 0 : 1
        }
        else if token.kind == .End
        {
            // The content of the fill ends with the closing tag of the fill itself.
            if not depth
            {
                break
            }

            depth -= 1
        }
    }

    return false
}

// Reads the picture fill as a picture that covers the slide.
private func directPicture(source: string, size: Math.Vector2, theme: *const SlideTheme)->SlideShape
{
    let markup = Format.toString("<p:pic><p:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"%{f0}\" cy=\"%{f0}\"/></a:xfrm></p:spPr><a:blipFill>%</p:pic>",
                                 size.x * 9525,
                                 size.y * 9525,
                                 source)
    return catch SlideShape.parse(markup, theme) orelse {}
}

// The layer that repeats a pattern over the slide.
private func patternHtml(source: string, size: Math.Vector2, theme: *const SlideTheme, placeholder: string)->String
{
    var shape: SlideShape
    shape.positioned = true
    shape.bounds     = {0, 0, size.x, size.y}
    shape.setPattern(drawingPatternTile(source, theme, placeholder))
    var images: Package.ImageCatalog
    shape.bakePicture(ref images)
    if shape.fillImage.isEmpty()
    {
        return {}
    }

    return Format.toString("<img alt=\"\" style=\"display:block;position:absolute;left:0;top:0;width:100vw;height:100vh;max-width:none;pointer-events:none\" src=\"data:image/png;base64,%\">", shape.fillImage)
}

private func directPictureHtml(shape: *SlideShape, images: *Package.ImageCatalog)->String
{
    const Styled = "max-width:100%;height:auto"
    const Cover  = "display:block;position:absolute;left:0;top:0;width:100vw;height:100vh;max-width:none;pointer-events:none"
    if shape.blipTile or shape.blipAlpha < 1
    {
        // Tiles and translucency are drawn into one bitmap of the slide's proportions.
        shape.bakePicture(images)
        var baked = shape.html
        baked.replace(Styled, Cover)
        return baked
    }

    var image = images.html(shape.blipId, 0, 0, "")
    let crop  = shape.blipCrop
    let inset = shape.fillRect
    let cropW = 1 - crop.x - crop.z
    let cropH = 1 - crop.y - crop.w
    let areaW = 1 - inset.x - inset.z
    let areaH = 1 - inset.y - inset.w
    if image.isEmpty() or
       cropW <= 0.01 or
       cropH <= 0.01 or
       areaW <= 0.01 or
       areaH <= 0.01
    {
        return {}
    }

    let imageW = areaW / cropW
    let imageH = areaH / cropH
    image.replace(Styled,
                  Format.toString("display:block;position:absolute;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vh;max-width:none",
                                  -crop.x * imageW * 100,
                                  -crop.y * imageH * 100,
                                  imageW * 100,
                                  imageH * 100))
    return Format.toString("<div style=\"position:absolute;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vh;overflow:hidden;pointer-events:none\">%</div>",
                           inset.x * 100,
                           inset.y * 100,
                           areaW * 100,
                           areaH * 100,
                           image)
}

private func sharedMarkup(html: string)->SharedBytes
{
    var storage: Array!{u8}
    storage.add(cast([..] const u8, html))
    return SharedBytes.create(#move storage)
}

// The entry of the theme's fill lists that a one-based style index names, or an empty string.
func themeFill(source: string, index: u64)->string
{
    let listName = index > 1000 ? "bgFillStyleLst" : "fillStyleLst"
    var ordinal  = index > 1000 ? 1000_u64 : 0_u64
    var scan     = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement(listName)
        {
            break
        }
    }

    if token.empty or not token.isElement(listName)
    {
        return ""
    }

    var depth = 0_u32
    var start = 0_u64
    while true
    {
        let at = scan.offset
        if not scan.next(ref token)
        {
            return ""
        }

        if token.kind == .Start
        {
            if not depth
            {
                ordinal += 1
                start   = at
                if token.empty and ordinal == index
                {
                    return source[start until scan.offset]
                }
            }

            if not token.empty
            {
                depth += 1
            }
        }
        else if token.kind == .End
        {
            if not depth
            {
                return ""
            }

            depth -= 1
            if not depth and ordinal == index
            {
                return source[start until scan.offset]
            }
        }
    }
}

private struct ThemeBitmap
{
    imageId: String
    colors:  [2] Color
    tinted:  bool
}

private func fullRectangle(token: *const Package.Token)->bool
{
    for name in ["l", "t", "r", "b"] where (token.attribute(name) orelse "0") != "0"
    {
        return false
    }

    return token.empty
}

// Supports a complete stretched picture and a single two-color effect.
private func readThemeBitmap(source, placeholder: string, theme: *const SlideTheme)->ThemeBitmap
{
    var result: #returntype
    var scan      = Package.Scanner.create(source)
    var token:  Package.Token
    var depth     = 0_u32
    var colorAt   = 0_u32
    var start     = 0_u64
    var stretched = false
    var inBlip    = false
    var inEffect  = false
    while true
    {
        let at = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.kind == .Start
        {
            switch depth
            {
            case 0:
                if not token.isElement("blipFill")
                {
                    return {}
                }

            case 1:
                if token.isElement("blip") and result.imageId.isEmpty()
                {
                    result.imageId = token.attribute("embed") orelse ""
                    inBlip         = not token.empty
                }
                else if token.isElement("stretch") and not stretched
                {
                    stretched = true
                }
                else if not token.isElement("srcRect") or not fullRectangle(ref token)
                {
                    return {}
                }

            case 2:
                if inBlip and
                   token.isElement("duotone") and
                   not inEffect and
                   not colorAt and
                   not token.empty
                {
                    inEffect = true
                }
                else if inBlip or not token.isElement("fillRect") or not fullRectangle(ref token)
                {
                    return {}
                }

            case 3:
                if not inEffect or
                   colorAt >= 2 or
                   (not token.isElement("srgbClr") and
                    not token.isElement("schemeClr") and
                    not token.isElement("sysClr"))
                {
                    return {}
                }

                start = at
            }

            if not token.empty
            {
                depth += 1
                continue
            }
        }
        else if token.kind == .End
        {
            depth -= 1
            if depth == 2 and inBlip
            {
                inEffect = false
                if colorAt != 2
                {
                    return {}
                }
            }
            else if depth == 1
            {
                inBlip = false
            }
        }
        else
        {
            continue
        }

        if depth == 3 and inEffect
        {
            let color = theme.transformedColor(source[start until scan.offset], linearTintShade: true, placeholder: placeholder)
            let rgb   = catch StrConv.toU32(Format.toString("0x%", color)) { return {} }
            result.colors[colorAt] = Color.fromArgb(0xFF000000 | rgb)
            colorAt += 1
        }
    }

    if scan.damaged or depth or not stretched or result.imageId.isEmpty()
    {
        return {}
    }

    result.tinted = colorAt == 2
    return result
}

private func duotonePng(image: *Image, colors: [2] Color)->Array!{u8} fail
{
    image.convertTo(.RGBA8)
    image.convertAlphaTo(.Straight)

    var palette: [256] Color
    for index in palette.count
    {
        palette[index] = Color.lerpRgb(colors[0], colors[1], cast(f32, index) / 255)
    }

    let pixels = image.pixels.toSlice()
    for index in image.byteCount / 4
    {
        let offset = index * 4

        // DrawingML duotone interpolates its endpoints on the source's encoded grayscale.
        let luma = (cast(u32, pixels[offset]) * 54 + cast(u32, pixels[offset + 1]) * 183 +
                    cast(u32, pixels[offset + 2]) * 19 + 128) >> 8
        let color = palette[luma]
        pixels[offset]     = color.r
        pixels[offset + 1] = color.g
        pixels[offset + 2] = color.b
    }

    return try Png.encodeToBytes(deref image)
}

private func themeBitmapHtml(parts: *const Package.PartReader, part: string, bitmap: *const ThemeBitmap)->SharedBytes fail
{
    let links = try parts.relationships(part)
    for ref link in links where link.id == bitmap.imageId and Utf8.endsWith(link.kind, "/image")
    {
        let entry = parts.tryFindEntry(link.path)
        if not entry or entry.uncompressedSize > 2 * 1024 * 1024
        {
            return {}
        }

        let extension = Path.lowercaseExtension(link.path)
        let isPng     = extension == ".png"
        if not isPng and extension != ".jpeg" and extension != ".jpg"
        {
            return {}
        }

        let decoder = isPng ? ImageCodecs.pngDecoder() : ImageCodecs.jpgDecoder()
        var bytes   = try Archive.Zip.loadEntry(parts.fileName, entry)
        var image   = try decoder.decode(bytes.toSlice(),
                                         DecodeOptions{decodePixels: bitmap.tinted, decodeMetadata: false, useDisplayColors: true,
                                                       maxInputBytes: 2 * 1024 * 1024, maxPixels: 4 * 1024 * 1024,
                                                       maxDecodedBytes: 16 * 1024 * 1024})
        if bitmap.tinted
        {
            bytes = try duotonePng(ref image, bitmap.colors)
        }

        if bytes.count > 2 * 1024 * 1024
        {
            return {}
        }

        var html: String = "<img alt=\"\" style=\"display:block;position:absolute;left:0;top:0;width:100%;height:100%;object-fit:fill;pointer-events:none\" src=\"data:"
        html += isPng or bitmap.tinted ? "image/png" : "image/jpeg"
        html += ";base64,"
        html += Base64.encode(bytes.toSlice())
        html += "\">"
        return sharedMarkup(html)
    }

    return {}
}

private func readThemeBackground(parts: *const Package.PartReader, part, source: string, index: u64, placeholder: string, theme: *const SlideTheme)->ThemeBackground
{
    let fill = themeFill(source, index)
    if not fill.count
    {
        return {}
    }

    var scan = Package.Scanner.create(fill)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            break
        }
    }

    if token.isElement("solidFill")
    {
        return {color: theme.transformedColor(fill, linearTintShade: true, placeholder: placeholder)}
    }

    let bitmap = readThemeBitmap(fill, placeholder, theme)
    if bitmap.imageId.isEmpty()
    {
        return {}
    }

    return {picture: catch themeBitmapHtml(parts, part, ref bitmap) orelse {}}
}
