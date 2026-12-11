#global internal
#global namespace Viewers.Rtf

using Core

struct Font
{
    id:       u32
    family:   String
    codePage: u32
}

// A bounded font or color table, ending before the enclosing destination's closing brace.
struct Catalog
{
    fonts:   Array!{Font}
    colors:  Array!{String}
    end:     u64
    limited: bool
}

impl Catalog
{
    func parse(source: [..] const u8, start, parentDepth: u64, fontTable: bool, documentPage: u32 = 1252)->Catalog fail
    {
        func digit(value: u8)->s32
        {
            if value >= '0' and value <= '9'
            {
                return cast(s32, value - '0')
            }

            if value >= 'a' and value <= 'f'
            {
                return cast(s32, value - 'a') + 10
            }

            if value >= 'A' and value <= 'F'
            {
                return cast(s32, value - 'A') + 10
            }

            return -1
        }

        var result:           #returntype
        var at              = start
        var depth           = 0_u64
        var fontId          = Swag.U32.Max
        var explicitPage:     u32
        var charsetPage:      u32
        var name:             String
        var red, green, blue: s32
        var hasColor        = false
        var skip:             bool
        var skipped:          Array!{bool}
        var unicodeFallback = 1_u64
        while at < source.count
        {
            if at - start > 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            let value    = source[at]
            let fontPage = explicitPage ? explicitPage : charsetPage
            let namePage = fontPage ? fontPage : documentPage
            if value == '}'
            {
                if not depth
                {
                    name.trim()
                    result.end     = at
                    result.limited = result.limited or not name.isEmpty() or hasColor
                    return result
                }

                skip  = skipped.popBack()
                depth -= 1
                at    += 1
            }
            else if value == '{'
            {
                depth += 1
                if parentDepth + depth > 128
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                skipped.add(skip)
                at += 1
            }
            else if value == '\\'
            {
                let control = try Control.parse(source, at)
                at = control.end
                if control.word == "bin"
                {
                    if not control.hasNumber or
                       control.number < 0 or
                       cast(u64, control.number) > source.count - at
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    at += cast(u64, control.number)
                    continue
                }

                if control.symbol == '\''
                {
                    if at + 2 > source.count
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    let high = digit(source[at])
                    let low  = digit(source[at + 1])
                    if high < 0 or low < 0
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    if fontTable and not skip
                    {
                        let byte = cast(u8, high * 16 + low)
                        result.limited = result.limited or (byte >= 128 and not supportedCodePage(namePage))
                        name.append(codePageRune(byte, namePage))
                        if name.count > 256
                        {
                            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                        }
                    }

                    at += 2
                    continue
                }

                if control.symbol == '*' or control.word == "falt" or control.word == "fname"
                {
                    skip = true
                }

                if skip
                {
                    continue
                }

                if fontTable
                {
                    if control.word == "f" and control.hasNumber and control.number >= 0
                    {
                        fontId       = cast(u32, control.number)
                        explicitPage = 0
                        charsetPage  = 0
                        name.clear()
                    }
                    else if control.word == "fcharset" and control.hasNumber
                    {
                        charsetPage = charsetCodePage(control.number)
                    }
                    else if control.word == "cpg" and control.hasNumber and control.number > 0
                    {
                        explicitPage = cast(u32, control.number)
                    }
                    else if control.word == "uc" and
                            control.hasNumber and
                            control.number >= 0 and
                            control.number <= 16
                    {
                        unicodeFallback = cast(u64, control.number)
                    }
                    else if control.word == "u" and
                            control.hasNumber and
                            control.number >= -32768 and
                            control.number <= 32767
                    {
                        let unit = cast(u32, control.number < 0 ? control.number + 65536 : control.number)
                        if unit < 0xD800 or unit > 0xDFFF
                        {
                            name.append(cast(rune, unit))
                        }
                        else
                        {
                            result.limited = true
                        }

                        var remaining = unicodeFallback
                        while remaining and at < source.count and source[at] != '{' and source[at] != '}'
                        {
                            if source[at] == '\\' and at + 1 < source.count
                            {
                                let escaped = try Control.parse(source, at)
                                at = escaped.end
                                if escaped.symbol == '\''
                                {
                                    if at + 2 > source.count
                                    {
                                        fail Errors.InvalidFormatError{texts().err_Invalid}
                                    }

                                    at += 2
                                }
                            }
                            else
                            {
                                at += 1
                            }

                            remaining -= 1
                        }
                    }
                    else if control.symbol == '\\' or control.symbol == '{' or control.symbol == '}'
                    {
                        name += control.symbol
                    }
                }
                else if control.word == "red" or control.word == "green" or control.word == "blue"
                {
                    if not control.hasNumber or control.number < 0 or control.number > 255
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    if control.word == "red"
                    {
                        red = control.number
                    }
                    else if control.word == "green"
                    {
                        green = control.number
                    }
                    else
                    {
                        blue = control.number
                    }

                    hasColor = true
                }
            }
            else
            {
                at += 1
                if skip
                {
                    continue
                }

                if value == ';'
                {
                    if fontTable
                    {
                        name.trim()
                        let family = name.toString()
                        var safe   = family.count <= 256 and family.count != 0
                        for byte in family where byte < 128 and
                                                 not Latin1.isLetterOrDigit(byte) and
                                                 byte != ' '_u8 and
                                                 byte != '-'_u8 and
                                                 byte != '.'_u8
                        {
                            safe = false
                        }

                        if fontId != Swag.U32.Max and safe
                        {
                            result.fonts.add(Font{fontId, String.from(family), fontPage})
                        }
                        else
                        {
                            result.limited = true
                        }

                        name.clear()
                        fontId       = Swag.U32.Max
                        explicitPage = 0
                        charsetPage  = 0
                    }
                    else
                    {
                        result.colors.add(hasColor ? Format.toString("%{X02}%{X02}%{X02}", red, green, blue) : String{})
                        red      = 0
                        green    = 0
                        blue     = 0
                        hasColor = false
                    }

                    if result.fonts.count > 1024 or result.colors.count > 4096
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
                else if fontTable and value != '\r' and value != '\n'
                {
                    result.limited = result.limited or (value >= 128 and not supportedCodePage(namePage))
                    name.append(codePageRune(value, namePage))
                    if name.count > 256
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
            }
        }

        fail Errors.InvalidFormatError{texts().err_Invalid}
    }
}
