#global internal
#global namespace Viewers.Pptx

using Core, Pixel

struct ThemeBackground
{
    color:   String
    picture: SharedBytes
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
    private entries: Array!{ThemeBackgroundEntry}
    private bytes:   u64
}

impl ThemeBackgroundCache
{
    mtd resolve(parts: *const Package.PartReader, part, source: string, index: u64, placeholder: string, theme: *const SlideTheme)->ThemeBackground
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

        let next = readThemeBackground(parts, part, source, index, placeholder, theme)
        if next.picture.toSlice().count > MaxBytes - .bytes
        {
            return {}
        }

        .bytes += next.picture.toSlice().count
        .entries.add(ThemeBackgroundEntry{part, index, placeholder, map, next})
        return next
    }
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
                                         DecodeOptions{decodePixels: bitmap.tinted, decodeMetadata: false,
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
        var storage: Array!{u8}
        storage.add(html.toSlice())
        return SharedBytes.create(#move storage)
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
