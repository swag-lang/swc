#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Rtf

using Core

// The generic face that stands for a font the host does not have.
enum FontKind
{
    Unknown
    Serif
    Sans
    Mono
    Cjk
}

struct Font
{
    id:        u32
    family:    String
    codePage:  u32
    alternate: String     // The `\falt` name that the document declares for a host without the face.
    kind:      FontKind
}

impl Font
{
    // The CSS stack of the font: its own name, its alternate, then the generic face of its family.
    mtd const stack()->String
    {
        var result = Format.toString("'%'", .family)
        if not .alternate.isEmpty() and .alternate != .family
        {
            result += Format.toString(",'%'", .alternate)
        }

        switch #complete .kind
        {
        case .Unknown: break
        case .Serif:   result += ",serif"
        case .Sans:    result += ",sans-serif"
        case .Mono:    result += ",monospace"
        case .Cjk:     result += ",cjk"
        }

        return result
    }

    // Guesses the generic face from the font's names when the table does not state a family.
    private func kindOf(name: string)->FontKind
    {
        for part in ["Courier", "Mono", "Consolas", "Typewriter", "Console"] where Utf8.indexOf(name, part, comparisonType: .Latin1NoCase) != Swag.U64.Max
        {
            return .Mono
        }

        for part in ["Times", "Roman", "Georgia", "Garamond", "Cambria", "Palatino", "Bookman", "Century Schoolbook", "Antiqua", "Liberation Serif", "DejaVu Serif", "Noto Serif"] where Utf8.indexOf(name, part, comparisonType: .Latin1NoCase) != Swag.U64.Max
        {
            return .Serif
        }

        return .Unknown
    }
}

// A bounded font or color table, ending before the enclosing destination's closing brace.
struct Catalog
{
    fonts:   Array!{Font}
    colors:  Array!{String}
    end:     u64
    limited: bool
}

private enum NameSlot
{
    Primary
    Alternate
    Skipped
}

private struct FontReader
{
    font:         Font
    open:         bool     // A `\f` names the font being read.
    explicitPage: u32
    charsetPage:  u32
    limited:      bool
    decoder:      Decoder
}

impl FontReader
{
    mtd const page(documentPage: u32)->u32
    {
        // A symbol face still spells its own name in the document's page.
        let page = .explicitPage ? .explicitPage : .charsetPage
        return page and page != SymbolPage ? page : documentPage
    }

    // Closes one entry of the table, which a semicolon ends.
    mtd finish(fonts: *Array!{Font})
    {
        func safe(name: string)->bool
        {
            for byte in name where byte < 128 and
                                   not Latin1.isLetterOrDigit(byte) and
                                   byte != ' '_u8 and
                                   byte != '-'_u8 and
                                   byte != '.'_u8
            {
                return false
            }

            return name.count != 0
        }

        .font.family.trim()
        .font.alternate.trim()
        if not safe(.font.alternate)
        {
            .limited = .limited or not .font.alternate.isEmpty()
            .font.alternate.clear()
        }

        if .open and safe(.font.family)
        {
            .font.codePage = .explicitPage ? .explicitPage : .charsetPage
            if .font.codePage == SymbolPage and Utf8.indexOf(.font.family, "dings", comparisonType: .Latin1NoCase) != Swag.U64.Max
            {
                .font.codePage = WingdingsPage
            }

            switch .font.codePage
            {
            case 932, 936, 949, 950:
                .font.kind = .Cjk

            default:
                if .font.kind == .Unknown
                {
                    .font.kind = Font.kindOf(.font.family)
                }

                if .font.kind == .Unknown
                {
                    .font.kind = Font.kindOf(.font.alternate)
                }
            }

            fonts.add(.font)
        }
        else
        {
            .limited = true
        }

        .font         = {}
        .open         = false
        .explicitPage = 0
        .charsetPage  = 0
    }
}

impl Catalog
{
    func parse(source: [..] const u8, start, parentDepth: u64, fontTable: bool, documentPage: u32 = 1252)->Catalog fail
    {
        return fontTable ? try parseFonts(source, start, parentDepth, documentPage) : try parseColors(source, start, parentDepth)
    }

    private func parseFonts(source: [..] const u8, start, parentDepth: u64, documentPage: u32)->Catalog fail
    {
        var result: #returntype
        var scan = Scanner.create(source, start, parentDepth)
        var token:  Token
        var reader: FontReader
        var slots:  Array!{NameSlot}
        var slot = NameSlot.Primary
        var unicodeFallback = 1_u64
        scan.limit = 1024 * 1024

        func name(reader: *FontReader, slot: NameSlot)->*String => slot == .Alternate ? ref reader.font.alternate : ref reader.font.family
        while try scan.next(ref token)
        {
            switch #complete token.kind
            {
            case .Open:
                slots.add(slot)

            case .Close:
                slot = slots.popBack()

            case .Bytes:
                if slot == .Skipped
                {
                    continue
                }

                for byte, index in token.bytes
                {
                    if byte == ';' and not token.escaped and slot == .Primary
                    {
                        reader.finish(ref result.fonts)
                        if result.fonts.count > 1024
                        {
                            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                        }

                        continue
                    }

                    reader.decoder.append(name(ref reader, slot), token.bytes[index until index + 1], reader.page(documentPage))
                    if name(ref reader, slot).count > 256
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }

            case .Control:
                let control = token.control
                switch control.symbol
                {
                case '*':

                    // `\*\falt` names the alternate; any other optional destination is metadata.
                    if slot == .Primary
                    {
                        slot = .Skipped
                    }

                case '\\', '{', '}':
                    if slot != .Skipped
                    {
                        name(ref reader, slot).append(cast(rune, control.symbol))
                    }
                }

                switch control.word
                {
                case "falt":
                    slot = .Alternate
                    reader.font.alternate.clear()
                    continue

                case "fname", "fontemb", "fontfile", "panose":
                    slot = .Skipped
                }

                if slot == .Skipped
                {
                    continue
                }

                switch control.word
                {
                case "f" where control.hasNumber and control.number >= 0:
                    reader         = {limited: reader.limited, open: true, decoder: reader.decoder}
                    reader.font.id = cast(u32, control.number)

                case "froman":
                    reader.font.kind = .Serif

                case "fswiss":
                    reader.font.kind = .Sans

                case "fmodern":
                    reader.font.kind = .Mono

                case "fcharset":
                    reader.charsetPage = charsetCodePage(control.number)

                case "cpg" where control.number > 0:
                    reader.explicitPage = cast(u32, control.number)

                case "uc" where control.number >= 0 and control.number <= 16:
                    unicodeFallback = cast(u64, control.number)

                case "u" where control.number >= -32768 and control.number <= 65535:
                    let unit = cast(u32, control.number < 0 ? control.number + 65536 : control.number)
                    if unit < 0xD800 or unit > 0xDFFF
                    {
                        name(ref reader, slot).append(cast(rune, unit))
                    }
                    else
                    {
                        result.limited = true
                    }

                    scan.skipFallback(unicodeFallback)
                }
            }
        }

        reader.font.family.trim()
        result.end     = scan.at
        result.limited = result.limited or
                         reader.limited or
                         reader.decoder.unsupported != 0 or
                         not reader.font.family.isEmpty()
        return result
    }

    private func parseColors(source: [..] const u8, start, parentDepth: u64)->Catalog fail
    {
        var result:   #returntype
        var scan     = Scanner.create(source, start, parentDepth)
        var token:    Token
        var channels: [3] s32
        var hasColor = false
        var skip     = Swag.U64.Max     // The depth of the optional destination being ignored.
        scan.limit = 1024 * 1024
        while try scan.next(ref token)
        {
            if skip != Swag.U64.Max
            {
                skip = scan.depth < skip ? Swag.U64.Max : skip
                continue
            }

            if token.kind == .Bytes
            {
                for byte in token.bytes where byte == ';'
                {
                    result.colors.add(hasColor ? Format.toString("%{X02}%{X02}%{X02}", channels[0], channels[1], channels[2]) : String{})
                    channels = [0, 0, 0]
                    hasColor = false
                    if result.colors.count > 4096
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }

                continue
            }

            if token.kind != .Control
            {
                continue
            }

            let control = token.control
            if control.symbol == '*'
            {
                skip = scan.depth
                continue
            }

            for word, index in ["red", "green", "blue"] where control.word == word
            {
                if not control.hasNumber or control.number < 0 or control.number > 255
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                channels[index] = control.number
                hasColor        = true
            }
        }

        result.end     = scan.at
        result.limited = hasColor
        return result
    }
}
