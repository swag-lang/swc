#global #[Swag.StrictSafety]
#global internal

using Core, Pixel

// One `@font-face` rule: the faces a document brings with it instead of naming an installed one.
struct HtmlFontFace
{
    family:      String
    sources:     Array!{String}     // Local paths, URLs and `data:` references, in the author's order.
    #[Swag.View]
    remote:      maybe *HtmlResourceStore     // Set when the sources are URLs for a host to supply.
    weightFirst: u32 = 400
    weightLast:  u32 = 400
    italic:      bool

    // Whether `unicode-range` leaves the basic letters in. A family split by script lists one file
    // for each; the text of a run is drawn with the one that can spell ordinary words.
    coversLatin:   bool = true
    media = HtmlNoNode
    disabled:      bool
    loadAttempted: bool
    #[Swag.View]
    typeFace:      maybe *const TypeFace
}

// The author face that answers one style, and what the painter must synthesize over it.
struct HtmlFontChoice
{
    #[Swag.View]
    typeFace: maybe *const TypeFace
    bold:     bool
    italic:   bool
}

// The author fonts of one document.
//
// A file is opened only once a style asks for its family, and the budget bounds what a hostile
// sheet can make the engine read. Parsed typefaces are keyed by their content and shared through
// Pixel's process-wide cache, so reopening a document never parses the same file twice.
struct HtmlFontFaces
{
    faces:    Array!{HtmlFontFace}
    attempts: u64
    bytes:    u64
}

impl HtmlFontFaces
{
    // Reads the descriptors of one `@font-face` rule. A rule with no family or no local source
    // leaves the document's fonts unchanged.
    mtd add(body: string, media: u32, origin: HtmlStyleSource)
        where ends .faces
        where .faces keeps origin.remote
    {
        const FaceLimit = 256_u64
        if .faces.count >= FaceLimit
        {
            return
        }

        var face = HtmlFontFace{media: media}
        for statement in htmlSplitValue(body, ';'_u8)
        {
            let text  = statement.toString()
            let colon = Utf8.indexOf(text, ':'_rune)
            if colon == Swag.U64.Max
            {
                continue
            }

            let value = Latin1.trim(text[colon + 1 to])
            let lower = String.from(value).toLower()
            switch String.from(Latin1.trim(text[0 until colon])).toLower().toString()
            {
            case "font-family":   face.family = htmlFontFamilyName(value)
            case "font-style":    face.italic = Utf8.startsWith(lower.toString(), "italic") or Utf8.startsWith(lower.toString(), "oblique")
            case "font-weight":   face.readWeight(lower.toString())
            case "unicode-range": face.coversLatin = htmlUnicodeRangeCovers(lower.toString(), 'A'_rune)
            case "src":           face.readSources(value, origin)
            }
        }

        if not face.family.isEmpty() and not face.sources.isEmpty()
        {
            .faces.add(#move face)
        }
    }

    // Keeps only the faces whose enclosing media conditions hold.
    mtd applyMedia(media: [..] const bool)
    {
        for ref face in .faces
        {
            face.disabled = face.media != HtmlNoNode and not media[face.media]
        }
    }

    // Returns the first usable face of a family, which names that family in a computed style, or
    // `HtmlNoNode` when the document provides none that loads.
    mtd familyIndex(name: string)->u32
        where waits
        where ends .faces
    {
        for index in .faces.count
        {
            if .isFaceOf(index, name) and .typeFaceOf(index) != null
            {
                return cast(u32, index)
            }
        }

        return HtmlNoNode
    }

    // Chooses the closest face of a family by the CSS font matching order: style, then weight.
    mtd choose(family, weight: u32, italic: bool)->HtmlFontChoice
        where waits
        where ends .faces
    {
        let name     = String.from(.faces[family].family.toString())
        var best     = HtmlNoNode
        var bestCost = Swag.U32.Max
        for index in .faces.count
        {
            if not .isFaceOf(index, name.toString())
            {
                continue
            }

            let cost = .faces[index].cost(weight, italic)
            if cost < bestCost and .typeFaceOf(index) != null
            {
                best     = cast(u32, index)
                bestCost = cost
            }
        }

        if best == HtmlNoNode
        {
            return {}
        }

        // A variable file declares the whole weight range but draws its default instance.
        let face      = ref .faces[best]
        let typeFace  = unwrap face.typeFace
        let drawsBold = face.weightLast > face.weightFirst ? typeFace.isBold() : face.weightLast >= 600
        return {typeFace, weight >= 600 and not drawsBold, italic and not face.italic}
    }

    private mtd const isFaceOf(index: u64, name: string)->bool
    {
        return not .faces[index].disabled and Utf8.compare(.faces[index].family.toString(), name, .Latin1NoCase) == 0
    }

    // Loads the first source of a face that parses, once.
    private mtd typeFaceOf(index: u64)->maybe *const TypeFace
    {
        let face = ref .faces[index]
        if not face.loadAttempted
        {
            face.loadAttempted = true
            for source in face.sources
            {
                if face.remote and not Utf8.startsWith(source.toString(), "data:", .Latin1NoCase)
                {
                    let entry = face.remote.want(source.toString(), source.toString(), .Font)
                    if not entry
                    {
                        continue
                    }

                    let state = face.remote.stateOf(entry)
                    if state == .Requested
                    {
                        // The rules are read again once it arrives.
                        face.loadAttempted = false
                        return null
                    }

                    face.typeFace = state == .Ready ? .create(entry.bytes.toSlice()) : null
                }
                else
                {
                    face.typeFace = .load(source.toString())
                }

                if face.typeFace != null
                {
                    break
                }
            }

            face.sources.clear()
        }

        return face.typeFace
    }

    private mtd load(source: string)->maybe *const TypeFace
    {
        const AttemptLimit = 128_u64
        const FileBytes    = 32 * 1024 * 1024_u64
        const TotalBytes   = 96 * 1024 * 1024_u64
        if .attempts >= AttemptLimit or .bytes >= TotalBytes
        {
            return null
        }

        .attempts += 1
        let limit = Math.min(FileBytes, TotalBytes - .bytes)
        var bytes: Array!{u8}
        if Utf8.startsWith(source, "data:", .Latin1NoCase)
        {
            let comma = Utf8.indexOf(source, ','_rune)
            if comma == Swag.U64.Max or not Utf8.contains(source[0 until comma], ";base64")
            {
                return null
            }

            bytes = catch Base64.decode(source[comma + 1 to], limit) { return null }
        }
        else
        {
            var stream = catch File.openReadRegular(source) { return null }
            let actual = catch stream.version() { return null }
            if not actual.size() or actual.size() > limit
            {
                return null
            }

            bytes.resize(actual.size())
            let read = catch stream.readExact(bytes.toSlice()) { return null }
            if not read
            {
                return null
            }
        }

        return .create(bytes.toSlice())
    }

    private mtd create(bytes: [..] const u8)->maybe *const TypeFace
    {
        .bytes += bytes.count

        // The identity is the content: two documents can both ship a different `body.ttf`.
        let digest = Hash.Sha256.compute(bytes)
        var key    = String.from("html-font:")
        for value in digest
        {
            key += Format.toString("%-", value)
        }

        return catch TypeFace.create(key.toString(), bytes) { return null }
    }
}

impl HtmlFontFace
{
    private mtd readWeight(value: string)
    {
        var weights: Array!{u32}
        for part in htmlSplitValue(value)
        {
            switch part.toString()
            {
            case "normal":
                weights.add(400)

            case "bold":
                weights.add(700)

            default:
                let number = htmlParseNumber(part.toString())
                if number.eat
                {
                    weights.add(cast(u32, Math.clamp(number.value, 1, 1000)))
                }
            }
        }

        if weights.count
        {
            .weightFirst = Math.min(weights.front(), weights.back())
            .weightLast  = Math.max(weights.front(), weights.back())
        }
    }

    // A later `src` replaces an earlier one, which is how a sheet hides a modern list from an old
    // browser. Containers this engine cannot read are left out rather than opened.
    private mtd readSources(value: string, origin: HtmlStyleSource)
    {
        const SourceLimit = 16_u64
        .sources.clear()
        for part in htmlSplitValue(value, ','_u8)
        {
            if .sources.count >= SourceLimit
            {
                return
            }

            let lower = String.from(part.toString()).toLower()
            if Utf8.contains(lower.toString(), "\"woff2") or
               Utf8.contains(lower.toString(), "'woff2") or
               Utf8.contains(lower.toString(), "embedded-opentype")
            {
                continue
            }

            let url = htmlCssUrl(part.toString())
            if Utf8.startsWith(url, "data:", .Latin1NoCase)
            {
                .sources.add(url)
                continue
            }

            if not url.count or not origin.directory.count
            {
                continue
            }

            if origin.remote
            {
                let target = origin.remote.resolve(origin.directory, url)
                if not target.isEmpty()
                {
                    .sources.add(target)
                    .remote = origin.remote
                }

                continue
            }

            let path = htmlLocalResourceFile(origin.directory, url, origin.root)
            if not path.isEmpty()
            {
                .sources.add(path)
            }
        }
    }

    // Orders the faces of one family for a wanted weight and style, the closest first.
    private mtd const cost(weight: u32, italic: bool)->u32
    {
        var result = .coversLatin ? 0_u32 : 100_000_u32
        if .italic != italic
        {
            result += 10_000
        }

        if weight >= .weightFirst and weight <= .weightLast
        {
            return result
        }

        // Normal weights look up to 500 first, light ones look lighter first, bold ones bolder.
        let heavier  = weight < .weightFirst
        let distance = heavier ? .weightFirst - weight : weight - .weightLast
        if weight >= 400 and weight <= 500
        {
            return result + distance + (not heavier ? 1000 : (.weightFirst <= 500 ? 0 : 2000))
        }

        let preferred = weight < 400 ? not heavier : heavier
        return result + distance + (preferred ? 0 : 1000)
    }
}

// Returns a family name without the quotes CSS lets an author put around it.
func htmlFontFamilyName(value: string)->string
{
    let name = Latin1.trim(value)
    if name.count >= 2 and (name[0] == '"' or name[0] == '\'')
    {
        return name[1 until name.count - 1]
    }

    return name
}

// Reports whether a lowercase `unicode-range` list contains a code point.
private func htmlUnicodeRangeCovers(value: string, wanted: rune)->bool
{
    func hexValue(character: u8)->u32
    {
        if not Latin1.isHexDigit(character)
        {
            return 0
        }

        return Latin1.isDigit(character) ? character - '0' : character - 'a' + 10
    }

    for range in htmlSplitValue(value, ','_u8)
    {
        let text = range.toString()
        if not Utf8.startsWith(text, "u+")
        {
            continue
        }

        var first:  u32
        var last:   u32
        var second: bool
        for character in text[2 to]
        {
            if character == '-'
            {
                second = true
                last   = 0
                continue
            }

            if not second
            {
                first = (first << 4) | hexValue(character)
            }

            last = (last << 4) | (character == '?' ? 15_u32 : hexValue(character))
        }

        if cast(u32, wanted) >= first and cast(u32, wanted) <= last
        {
            return true
        }
    }

    return false
}
