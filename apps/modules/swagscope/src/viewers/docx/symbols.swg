#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Docx

using Core

private const BoxMarkup = "<span style=\"display:inline-block;box-sizing:border-box;width:0.8em;height:0.8em;border:1px solid;line-height:0.75em;font-size:0.95em;text-align:center;\">%</span>"

// The markup of a character of a symbol font, or nothing when it has no counterpart here.
// `code` is a position in the font, with or without the private-use offset 0xF000 that Word adds.
func symbolText(font: string, code: u32)->String
{
    let at        = code >= 0xF000 and code <= 0xF0FF ? code - 0xF000 : code
    let wingdings = Utf8.compare(font, "Wingdings", .Latin1NoCase) == 0
    var c         = 0_u32
    if wingdings or Utf8.compare(font, "Symbol", .Latin1NoCase) == 0
    {
        c = cast(u32, Package.symbolFontRune(at, wingdings))

        // Boxes are drawn, because few fonts have a form's ticked box.
        if wingdings
        {
            switch c
            {
            case 0x25A1: return Format.toString(BoxMarkup, "")
            case 0x2611: return Format.toString(BoxMarkup, "&#10003;")
            case 0x2612: return Format.toString(BoxMarkup, "&#215;")
            }
        }
    }
    else if code < 0xE000 or code > 0xF8FF
    {
        c = code
    }

    return c >= 0x20 ? Format.toString("&#%;", c) : String{}
}
