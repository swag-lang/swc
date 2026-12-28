#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

// The longest side, in pixels, of a fill that is composed before it is painted.
private const FillLongestSide = 1024.0_f32

// How a bitmap covers a picture or a shape.
struct ShapeBitmap
{
    link:    String           // The relationship of the bitmap, or nothing for a pattern.
    crop:    Math.Vector4     // The left, top, right and bottom parts left out, as signed fractions of the bitmap.
    inset:   Math.Vector4     // The left, top, right and bottom margins, as signed fractions of the box.
    alpha:   f32 = 1
    tiled:   bool
    offset:  Math.Vector2     // Where the tiles start, in pixels from the place that `align` names.
    scale:   Math.Vector2 = {1, 1}
    mirror:  String
    align:   String
    pattern: String     // The preset pattern, whose bitmap repeats at its own size.
    ink:     u32 = 0xFF000000
    paper:   u32 = 0xFFFFFFFF
    flipped: [2] bool     // Mirrored from left to right, and from top to bottom.

    area:  Math.Rectangle = {0, 0, 1, 1}     // The part of the box that the bitmap covers, in fractions.
    shown: bool     // The bitmap is ready to paint.
}

// Whether the 8 by 8 cell of a preset pattern is inked at `x`, `y`. `known` is cleared for a pattern that a plain
// density stands in for.
private func patternInk(name: string, x, y: u32, known: *bool)->bool
{
    // An ordered matrix spreads a density evenly.
    func density(x, y, count: u32)->bool
    {
        var rank = 0_u32
        for bit in 3
        {
            let a = (x >> cast(u32, bit)) & 1
            let b = (y >> cast(u32, bit)) & 1
            rank = rank * 4 + ((a ^ b) * 2 + b)
        }

        return rank < count
    }

    let down = (x + 8 - y) % 8
    let up   = (x + y) % 8
    switch name
    {
    case "pct5":                  return density(x, y, 3)
    case "pct10":                 return density(x, y, 6)
    case "pct20":                 return density(x, y, 13)
    case "pct25":                 return density(x, y, 16)
    case "pct30":                 return density(x, y, 19)
    case "pct40":                 return density(x, y, 26)
    case "pct50":                 return density(x, y, 32)
    case "pct60":                 return density(x, y, 38)
    case "pct70":                 return density(x, y, 45)
    case "pct75":                 return density(x, y, 48)
    case "pct80":                 return density(x, y, 51)
    case "pct90":                 return density(x, y, 58)
    case "horz":                  return y == 0
    case "vert":                  return x == 0
    case "ltHorz":                return y % 4 == 0
    case "ltVert":                return x % 4 == 0
    case "dkHorz":                return y % 4 < 2
    case "dkVert":                return x % 4 < 2
    case "narHorz":               return y % 2 == 0
    case "narVert":               return x % 2 == 0
    case "dashHorz":              return y % 4 == 0 and (x < 4) == (y < 4)
    case "dashVert":              return x % 4 == 0 and (x < 4) == (y < 4)
    case "dnDiag":                return down == 0
    case "upDiag":                return up == 0
    case "ltDnDiag":              return down % 4 == 0
    case "ltUpDiag":              return up % 4 == 0
    case "dkDnDiag":              return down % 4 < 2
    case "dkUpDiag":              return up % 4 < 2
    case "wdDnDiag":              return down < 3
    case "wdUpDiag":              return up < 3
    case "dashDnDiag":            return down % 4 == 0 and y < 4
    case "dashUpDiag":            return up % 4 == 0 and y < 4
    case "cross", "lgGrid":       return x == 0 or y == 0
    case "smGrid":                return x % 4 == 0 or y % 4 == 0
    case "dotGrid":               return (x == 0 and y % 2 == 0) or (y == 0 and x % 2 == 0)
    case "diagCross", "openDmnd": return down == 0 or up == 0
    case "dotDmnd":               return (down == 0 or up == 0) and x % 2 == 0
    case "smCheck":               return (x % 4 < 2) == (y % 4 < 2)
    case "lgCheck":               return (x < 4) == (y < 4)
    case "solidDmnd":             return Math.abs(cast(s32, x) - 4) + Math.abs(cast(s32, y) - 4) < 4
    case "horzBrick":             return y % 4 == 0 or x == (y < 4 ? 0_u32 : 4)
    case "diagBrick":             return up == 0 or (down == 0 and x < 4)
    case "zigZag":                return y % 4 == (x < 4 ? x : 7 - x)
    }

    deref known = false
    return density(x, y, 24)
}

private func floorDivide(value, by: s64)->s64 => value >= 0 ? value / by : -((by - 1 - value) / by)

// The even color that a preset pattern gives from afar, for the parts of a chart too small to show its cells.
func patternShade(name: string, ink, paper: u32)->u32
{
    var known = true
    var count = 0_u32
    for y in 8_u32
    {
        for x in 8_u32
        {
            count += patternInk(name, x, y, ref known) ? 1 : 0
        }
    }

    return Color.lerp(Color.fromArgb(paper), Color.fromArgb(ink), cast(f32, count) / 64).argb
}

private func patternImage(bitmap: *const ShapeBitmap)->struct {image: Image, known: bool}
{
    var image = Image.create(8, 8, .BGRA8)
    var known = true
    for y in 8_u32
    {
        for x in 8_u32
        {
            let ink   = Color.fromArgb(patternInk(bitmap.pattern, x, y, ref known) ? bitmap.ink : bitmap.paper)
            let pixel = image.pixels.storage() + (7 - y) * cast(u32, image.rowStride) + x * 4
            pixel[0] = ink.b
            pixel[1] = ink.g
            pixel[2] = ink.r
            pixel[3] = ink.a
        }
    }

    return {image, known}
}

// Reads the two colors of a `pattFill` into `bitmap`.
func readPatternFill(scan: *Package.Scanner, theme: *const Package.OfficeTheme, name: string)->ShapeBitmap
{
    var bitmap = ShapeBitmap{pattern: name}
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("pattFill")
        {
            break
        }

        if token.kind == .Start and not token.empty and token.isElement("fgClr")
        {
            let color = readDrawingSolidFill(scan, theme, "fgClr")
            bitmap.ink = color ? color : bitmap.ink
        }
        else if token.kind == .Start and not token.empty and token.isElement("bgClr")
        {
            let color = readDrawingSolidFill(scan, theme, "bgClr")
            bitmap.paper = color ? color : bitmap.paper
        }
    }

    return bitmap
}

impl ShapeBitmap
{
    mtd const wanted()->bool => not .link.isEmpty() or not .pattern.isEmpty()

    // Whether the bitmap is stretched over its box without a change.
    mtd const isWhole()->bool
    {
        return .pattern.isEmpty() and
               not .tiled and
               .crop == Math.Vector4{} and
               .inset == Math.Vector4{} and
               .alpha >= 1 and
               not .flipped[0] and
               not .flipped[1]
    }

    // The box that the whole bitmap takes so that its visible part fills the insets, in fractions.
    private mtd const placement()->Math.Rectangle
    {
        let width  = Math.max(1 - .crop.x - .crop.z, 0.001)
        let height = Math.max(1 - .crop.y - .crop.w, 0.001)
        let full   = Math.Vector2{(1 - .inset.x - .inset.z) / width, (1 - .inset.y - .inset.w) / height}
        return {.inset.x - .crop.x * full.x, .inset.y - .crop.y * full.y, full.x, full.y}
    }

    // Makes `image` ready to paint in a box of `size` pixels. Returns false when the fill is only approximated.
    //
    // A bitmap that covers the box is stretched while painting. Tiles, and a bitmap that leaves margins, are composed
    // first, because an outline has only one paint.
    mtd finish(image: *Image, size: Math.Vector2)->bool
    {
        .shown = false
        if not .pattern.isEmpty()
        {
            var cell = patternImage(me)
            deref image = #move cell.image
            .shown      = true
            return cell.known
        }

        if not image.isValid()
        {
            return false
        }

        var exact = true
        .area  = .placement()
        .shown = true
        let covers = .area.x <= 0.001 and .area.y <= 0.001 and .area.right() >= 0.999 and .area.bottom() >= 0.999
        if .tiled or not covers
        {
            exact = .compose(image, size)
        }

        if .flipped[0] or .flipped[1]
        {
            if .flipped[0]
            {
                image.rotate(.HalfTurn)
                .area.x = 1 - .area.right()
            }

            if .flipped[1]
            {
                .area.y = 1 - .area.bottom()
            }

            if .flipped[0] != .flipped[1]
            {
                image.flip()
            }
        }

        return exact
    }

    private mtd compose(image: *Image, size: Math.Vector2)->bool
    {
        let longest = Math.max(size.x, size.y)
        if size.x < 1 or size.y < 1
        {
            return false
        }

        let reduce = Math.min(FillLongestSide / longest, 1)
        let width  = Math.max(cast(s32, Math.round(size.x * reduce)), 1)
        let height = Math.max(cast(s32, Math.round(size.y * reduce)), 1)
        var place  = Math.Rectangle{.area.x * cast(f32, width), .area.y * cast(f32, height),
                                    .area.width * cast(f32, width), .area.height * cast(f32, height)}
        if .tiled
        {
            place.width  = cast(f32, image.width) * .scale.x * reduce
            place.height = cast(f32, image.height) * .scale.y * reduce
            let side = .align.toString()
            let horz = side == "ctr" or side == "t" or side == "b" ? 0.5_f32 : side == "r" or side == "tr" or side == "br" ? 1 : 0
            let vert = side == "ctr" or side == "l" or side == "r" ? 0.5_f32 : side == "b" or side == "bl" or side == "br" ? 1 : 0
            place.x = (cast(f32, width) - place.width) * horz + .offset.x * reduce
            place.y = (cast(f32, height) - place.height) * vert + .offset.y * reduce
        }

        let copyW = Math.max(cast(s64, Math.round(place.width)), 1)
        let copyH = Math.max(cast(s64, Math.round(place.height)), 1)
        if copyW > 4096 or copyH > 4096 or copyW * copyH > 4 * 1024 * 1024
        {
            return false
        }

        let smaller = copyW < image.width or copyH < image.height
        var copy    = image.resized(cast(s32, copyW), cast(s32, copyH), smaller ? .Area : .Bilinear)
        copy.convertTo(.BGRA8)
        var result  = Image.create(width, height, .BGRA8, alphaMode: copy.alphaMode)
        let left    = cast(s64, Math.round(place.x))
        let top     = cast(s64, Math.round(place.y))
        let mirrorX = .mirror == "x" or .mirror == "xy"
        let mirrorY = .mirror == "y" or .mirror == "xy"
        for y in height
        {
            let row     = floorDivide(cast(s64, y) - top, copyH)
            var sourceY = cast(s64, y) - top - row * copyH
            sourceY = mirrorY and (row & 1) != 0 ? copyH - 1 - sourceY : sourceY
            let target = cast([*] u32, result.pixels.storage() + cast(u64, height - 1 - y) * cast(u64, result.rowStride))
            let source = cast([*] const u32, copy.pixels.storage() + cast(u64, copyH - 1 - sourceY) * cast(u64, copy.rowStride))
            for x in width
            {
                let column  = floorDivide(cast(s64, x) - left, copyW)
                var sourceX = cast(s64, x) - left - column * copyW
                sourceX   = mirrorX and (column & 1) != 0 ? copyW - 1 - sourceX : sourceX
                target[x] = .tiled or (not row and not column) ? source[sourceX] : 0
            }
        }

        deref image = #move result
        .area       = {0, 0, 1, 1}
        return true
    }

    // The paint of the bitmap over the box `rect`.
    mtd const brush(texture: Texture, rect: Math.Rectangle)->Brush
    {
        var result = .pattern.isEmpty() ? Brush.createTexture(texture) : Brush.createTiled(texture)
        result.setOpacityF32(.alpha)
        result.mapOver({rect.x + .area.x * rect.width, rect.y + .area.y * rect.height, .area.width * rect.width, .area.height * rect.height})
        return result
    }
}
