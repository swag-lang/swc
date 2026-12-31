#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Docx

using Core

// The characters of the Symbol font from 0x61 that are Greek letters.
private const SymbolGreek         = "αβχδεφγηιϕκλμνοπθρστυϖωξψζ"
private const SymbolGreekCapitals = "ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ"

private const BoxMarkup = "<span style=\"display:inline-block;box-sizing:border-box;width:0.8em;height:0.8em;border:1px solid;line-height:0.75em;font-size:0.95em;text-align:center;\">%</span>"

// The markup of a character of a symbol font, or nothing when it has no counterpart here.
// `code` is a position in the font, with or without the private-use offset 0xF000 that Word adds.
func symbolText(font: string, code: u32)->String
{
    let at = code >= 0xF000 and code <= 0xF0FF ? code - 0xF000 : code
    var c  = 0_u32
    if Utf8.compare(font, "Symbol", .Latin1NoCase) == 0
    {
        c = symbolRune(at)
    }
    else if Utf8.compare(font, "Wingdings", .Latin1NoCase) == 0
    {
        // Boxes are drawn, because few fonts have a form's ticked box.
        switch at
        {
        case 0x6F, 0x70, 0x71, 0x72, 0xA8: return Format.toString(BoxMarkup, "")
        case 0xFE: return Format.toString(BoxMarkup, "&#10003;")
        case 0xFD: return Format.toString(BoxMarkup, "&#215;")
        }

        c = wingdingsRune(at)
    }
    else if code < 0xE000 or code > 0xF8FF
    {
        c = code
    }

    return c >= 0x20 ? Format.toString("&#%;", c) : String{}
}

private func symbolRune(at: u32)->u32
{
    if at >= 'a' and at <= 'z' or at >= 'A' and at <= 'Z'
    {
        let small = at >= 'a'
        var index = at - (small ? cast(u32, 'a') : cast(u32, 'A'))
        let source: string = small ? SymbolGreek : SymbolGreekCapitals
        var from  = 0_u64
        while from < source.count
        {
            let {c, eat} = Utf8.decodeRune(source[from to])
            if not index
            {
                return cast(u32, c)
            }

            index -= 1
            from  += Math.max(eat, 1)
        }
    }

    switch at
    {
    case 0x22:
        return 0x2200     // for all

    case 0x24:
        return 0x2203     // there exists

    case 0x27:
        return 0x220B

    case 0x2D:
        return 0x2212

    case 0x40:
        return 0x2245

    case 0x5C:
        return 0x2234

    case 0x5E:
        return 0x22A5

    case 0x7E:
        return 0x223C

    case 0xA2:
        return 0x2032

    case 0xA3:
        return 0x2264

    case 0xA5:
        return 0x221E

    case 0xA7:
        return 0x2663

    case 0xA8:
        return 0x2666

    case 0xA9:
        return 0x2665

    case 0xAA:
        return 0x2660

    case 0xAB:
        return 0x2194

    case 0xAC:
        return 0x2190

    case 0xAD:
        return 0x2191

    case 0xAE:
        return 0x2192

    case 0xAF:
        return 0x2193

    case 0xB0:
        return 0x00B0

    case 0xB1:
        return 0x00B1

    case 0xB2:
        return 0x2033

    case 0xB3:
        return 0x2265

    case 0xB4:
        return 0x00D7

    case 0xB5:
        return 0x221D

    case 0xB6:
        return 0x2202

    case 0xB7:
        return 0x2022

    case 0xB8:
        return 0x00F7

    case 0xB9:
        return 0x2260

    case 0xBA:
        return 0x2261

    case 0xBB:
        return 0x2248

    case 0xBC:
        return 0x2026

    case 0xC4:
        return 0x2297

    case 0xC5:
        return 0x2295

    case 0xC6:
        return 0x2205

    case 0xC7:
        return 0x2229

    case 0xC8:
        return 0x222A

    case 0xC9:
        return 0x2283

    case 0xCA:
        return 0x2287

    case 0xCC:
        return 0x2282

    case 0xCD:
        return 0x2286

    case 0xCE:
        return 0x2208

    case 0xCF:
        return 0x2209

    case 0xD0:
        return 0x2220

    case 0xD1:
        return 0x2207

    case 0xD2:
        return 0x00AE

    case 0xD3:
        return 0x00A9

    case 0xD4:
        return 0x2122

    case 0xD5:
        return 0x220F

    case 0xD6:
        return 0x221A

    case 0xD7:
        return 0x22C5

    case 0xD8:
        return 0x00AC

    case 0xD9:
        return 0x2227

    case 0xDA:
        return 0x2228

    case 0xDB:
        return 0x21D4

    case 0xDC:
        return 0x21D0

    case 0xDD:
        return 0x21D1

    case 0xDE:
        return 0x21D2

    case 0xDF:
        return 0x21D3

    case 0xE5:
        return 0x2211

    case 0xF2:
        return 0x222B
    }

    // The digits and the marks around them keep their ASCII places.
    return at >= 0x20 and at <= 0x3F or at == 0x5B or at == 0x5D or at == 0x7B or at == 0x7C or at == 0x7D ? at : 0
}

private func wingdingsRune(at: u32)->u32
{
    // The digits in white and in black circles.
    if at >= 0x81 and at <= 0x8A
    {
        return 0x2460 + at - 0x81
    }

    if at >= 0x8C and at <= 0x95
    {
        return 0x2776 + at - 0x8C
    }

    switch at
    {
    case 0x22:
        return 0x2702     // scissors

    case 0x28:
        return 0x260E     // telephone

    case 0x2A:
        return 0x2709     // envelope

    case 0x36:
        return 0x231B

    case 0x45:
        return 0x261C

    case 0x46:
        return 0x261E

    case 0x4A:
        return 0x263A

    case 0x4C:
        return 0x2639

    case 0x6C:
        return 0x25CF

    case 0x6D:
        return 0x25CB

    case 0x6E:
        return 0x25A0

    case 0x73, 0x74, 0x75:
        return 0x25C6

    case 0x76:
        return 0x2756

    case 0x77:
        return 0x2B25

    case 0x9E:
        return 0x00B7

    case 0x9F:
        return 0x2022

    case 0xA0:
        return 0x25AA

    case 0xA1:
        return 0x25CB

    case 0xA7:
        return 0x25AA

    case 0xAB:
        return 0x2605

    case 0xD8:
        return 0x27A2

    case 0xDF:
        return 0x2190

    case 0xE0:
        return 0x2192

    case 0xE1:
        return 0x2191

    case 0xE2:
        return 0x2193

    case 0xE8:
        return 0x2794

    case 0xEF:
        return 0x21E6

    case 0xF0:
        return 0x21E8

    case 0xF1:
        return 0x21E7

    case 0xF2:
        return 0x21E9

    case 0xF3:
        return 0x2B04

    case 0xFB:
        return 0x2717     // cross

    case 0xFC:
        return 0x2713     // tick
    }

    return 0
}
