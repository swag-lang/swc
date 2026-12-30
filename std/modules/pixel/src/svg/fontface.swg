#global #[Swag.StrictSafety]
#global internal
#global namespace Svg

using Core

// One `@font-face` rule: a face that the document brings with it.
struct FontFace
{
    family:      String
    source:      string = ""     // The `src` list, which borrows the stylesheet.
    ranges:      string = ""     // The `unicode-range` list, or empty for every character.
    weightFirst: u32    = 400
    weightLast:  u32    = 400
    italic:      bool
    wasTried:    bool
    #[Swag.View]
    typeFace: maybe *const TypeFace
}

// The face that answers one style, and what the painter must add to it.
struct FontChoice
{
    #[Swag.View]
    typeFace: maybe *const TypeFace
    bold:     bool
    italic:   bool
}

// The font faces of one document.
//
// A face is decoded when a text first asks for it, within a budget. Pixel keeps the faces of every document in one
// cache under a digest of their bytes, so opening a document again does not read its fonts again.
struct FontFaces
{
    faces: Array!{FontFace}
    bytes: u64
}

impl FontFaces
{
    // Reads the descriptors of an `@font-face` block.
    mtd add(body: string)
        where ends .faces
        where .faces keeps body
    {
        const FaceLimit = 64_u64
        if .faces.count >= FaceLimit
        {
            return
        }

        var face: FontFace
        var start = 0_u64
        while start < body.count
        {
            let end       = styleBlockEnd(body, start, ";")
            let statement = body[start until end]
            start = end + 1
            let colon = Utf8.indexOf(statement, ":")
            if colon == Swag.U64.Max
            {
                continue
            }

            let value = Latin1.trim(statement[colon + 1 to])
            switch String.toLower(Latin1.trim(statement[0 until colon])).toString()
            {
            case "font-family":   face.family = String.toLower(unquotedName(value))
            case "font-weight":   face.readWeight(value)
            case "unicode-range": face.ranges = value
            case "src":           face.source = value
            case "font-style":    face.italic = Utf8.startsWith(value, "italic", .Latin1NoCase) or Utf8.startsWith(value, "oblique", .Latin1NoCase)
            }
        }

        if not face.family.isEmpty() and face.source.count
        {
            .faces.add(#move face)
        }
    }

    // Chooses the closest face of a family that can spell `letter`: by style, then by weight.
    mtd choose(family: string, weight: u32, italic: bool, letter: rune)->FontChoice
        where waits
    {
        var best: maybe *FontFace
        var bestCost = Swag.U32.Max
        for ref face in .faces
        {
            if Utf8.compare(face.family.toString(), family, .Latin1NoCase) != 0 or not covers(face.ranges, letter)
            {
                continue
            }

            // The last of two equal faces wins, as the last of two equal declarations does.
            let cost = face.cost(weight, italic)
            if cost <= bestCost and .load(face) and face.typeFace!.face.glyphIndex(letter)
            {
                best     = face
                bestCost = cost
            }
        }

        if not best
        {
            return {}
        }

        // A variable file declares its whole range of weights, but draws its default instance.
        let face      = best
        let typeFace  = unwrap face.typeFace
        let drawsBold = face.weightLast > face.weightFirst ? typeFace.isBold() : face.weightLast >= 600
        return {typeFace, weight >= 600 and not drawsBold, italic and not face.italic}
    }

    // Decodes the first source of a face that holds a readable font, once.
    private mtd load(face: *FontFace)->bool
    {
        if face.wasTried
        {
            return face.typeFace != null
        }

        const SourceLimit = 8
        face.wasTried = true
        var start = 0_u64
        for _ in SourceLimit
        {
            if start >= face.source.count
            {
                break
            }

            let end = styleBlockEnd(face.source, start, ",")
            face.typeFace = .loadSource(Latin1.trim(face.source[start until end]))
            if face.typeFace
            {
                return true
            }

            start = end + 1
        }

        return false
    }

    // Only the fonts inside the document are read: `local()` and addresses are left to the next source.
    private mtd loadSource(source: string)->maybe *const TypeFace
    {
        const FileBytes  = 16 * 1024 * 1024_u64
        const TotalBytes = 48 * 1024 * 1024_u64
        if not Utf8.startsWith(source, "url(", .Latin1NoCase)
        {
            return null
        }

        let end   = styleBlockEnd(source, 4, ")")
        let url   = unquotedName(source[4 until end])
        let comma = Utf8.indexOf(url, ",")
        if comma == Swag.U64.Max or
           not Utf8.startsWith(url, "data:", .Latin1NoCase) or
           not Utf8.endsWith(url[0 until comma], ";base64", .Latin1NoCase)
        {
            return null
        }

        let bytes = catch Base64.decode(url[comma + 1 to], Math.min(FileBytes, TotalBytes - .bytes)) { return null }
        .bytes += bytes.count
        var key = String.from("svg-font:")
        for value in Hash.Sha256.compute(bytes.toSlice())
        {
            key += Format.toString("%{X02}", value)
        }

        return catch TypeFace.create(key.toString(), bytes.toSlice()) { return null }
    }
}

impl FontFace
{
    private mtd readWeight(value: string)
    {
        var count = 0
        for part in Tokenize.split(value, " ")
        {
            var weight = 400_u32
            switch String.toLower(part).toString()
            {
            case "":       continue
            case "normal": break
            case "bold":   weight = 700

            default: let number = catch StrConv.toF64(part)
            {
                return
            }
                weight = cast(u32, Math.clamp(number, 1.0, 1000.0))
            }

            .weightFirst = count ? Math.min(.weightFirst, weight) : weight
            .weightLast  = count ? Math.max(.weightLast, weight) : weight
            count        += 1
        }
    }

    // Orders the faces of a family for a style, the closest first.
    private mtd const cost(weight: u32, italic: bool)->u32
    {
        let result = .italic != italic ? 10_000_u32 : 0
        if weight >= .weightFirst and weight <= .weightLast
        {
            return result
        }

        // A normal weight looks up to 500 first, a light one looks for a lighter one first, a bold one for a bolder one.
        let isHeavier = weight < .weightFirst
        let distance  = isHeavier ? .weightFirst - weight : weight - .weightLast
        if weight >= 400 and weight <= 500
        {
            return result + distance + (not isHeavier ? 1000_u32 : .weightFirst <= 500 ? 0 : 2000)
        }

        return result + distance + ((weight < 400) == isHeavier ? 1000_u32 : 0)
    }
}

// Returns a name or an address without the quotes around it.
func unquotedName(text: string)->string
{
    let name = Latin1.trim(text)
    if name.count >= 2 and (name[0] == '"' or name[0] == '\'') and name[name.count - 1] == name[0]
    {
        return Latin1.trim(name[1 until name.count - 1])
    }

    return name
}

// Whether a `unicode-range` list holds a character. An empty list holds them all.
private func covers(ranges: string, letter: rune)->bool
{
    if not ranges.count
    {
        return true
    }

    for part in Tokenize.split(ranges, ",")
    {
        let text = Latin1.trim(part)
        if text.count < 3 or text.count > 15 or (text[0] != 'u' and text[0] != 'U') or text[1] != '+'
        {
            continue
        }

        // `U+4??` stands for `U+400-4FF`.
        var first, last: u32
        var hasLast:     bool
        for digit in text[2 to]
        {
            if digit == '-'
            {
                hasLast = true
                last    = 0
                continue
            }

            let isWild = digit == '?'
            let value  = isWild or not Latin1.isHexDigit(digit) ? 0_u32 : Latin1.isDigit(digit) ? cast(u32, digit - '0') : cast(u32, (digit | 0x20) - 'a' + 10)
            if not hasLast
            {
                first = first << 4 | value
            }

            last = last << 4 | (isWild ? 15_u32 : value)
        }

        if cast(u32, letter) >= first and cast(u32, letter) <= last
        {
            return true
        }
    }

    return false
}
