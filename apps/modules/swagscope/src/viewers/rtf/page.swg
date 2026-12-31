#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Rtf

using Core

enum SectionBreak
{
    Page
    Continuous
    Odd
    Even
}

enum PageVariant
{
    Default
    First
    Even
}

const PageNumberMarker = "<!--rtf-page-->"
const PageCountMarker  = "<!--rtf-pages-->"

// The sheet and the running texts of one section, in twips. The defaults are those of the format.
struct Section
{
    width:       s32     = 12240
    height:      s32     = 15840
    margins:     [4] s32 = [1440, 1800, 1440, 1800]     // In the order of `Side`.
    headerY:     s32     = 720
    footerY:     s32     = 720
    headers:     [PageVariant.count] u32     // One past an entry of the reader's running texts, or 0.
    footers:     [PageVariant.count] u32
    numberStart: s32     = -1     // The first page number, or -1 to follow the section before.
    numbering:   u32     // A `\levelnfc` number format.
    opening:     SectionBreak
    titlePage:   bool
}

struct Page
{
    section: Section
    first:   bool     // The page opens its section.
    html:    String
    notes:   Array!{u64}     // Footnotes that the page refers to.
}

impl Section
{
    // Applies a control that measures or numbers the pages of a section. Returns false when `word` is not one.
    mtd read(word: string, number: s32, hasNumber: bool)->bool
    {
        // Word writes a negative margin for an exact one, which a tall running text cannot push away.
        let distance = Math.min(Math.abs(Math.max(number, -31680)), 31680)
        switch word
        {
        case "paperw", "pgwsxn" where number >= 1440 and number <= 63360:   .width = number
        case "paperh", "pghsxn" where number >= 1440 and number <= 63360:   .height = number
        case "margt", "margtsxn":                                           .margins[0] = distance
        case "margl", "marglsxn":                                           .margins[1] = distance
        case "margb", "margbsxn":                                           .margins[2] = distance
        case "margr", "margrsxn":                                           .margins[3] = distance
        case "headery":                                                     .headerY = distance
        case "footery":                                                     .footerY = distance
        case "titlepg":                                                     .titlePage = not hasNumber or number != 0
        case "sbkpage", "sbkcol":                                           .opening = .Page
        case "sbknone":                                                     .opening = .Continuous
        case "sbkodd":                                                      .opening = .Odd
        case "sbkeven":                                                     .opening = .Even
        case "pgnrestart":                                                  .numberStart = Math.max(.numberStart, 1)
        case "pgnstarts", "pgnstart" where number >= 0 and number <= 32767: .numberStart = number
        case "pgndec":                                                      .numbering = 0
        case "pgnucrm":                                                     .numbering = 1
        case "pgnlcrm":                                                     .numbering = 2
        case "pgnucltr":                                                    .numbering = 3
        case "pgnlcltr":                                                    .numbering = 4
        default:                                                            return false
        }

        return true
    }

    // The running text of a page, or 0. A first page of its own stays bare when it has none.
    mtd const running(footer, first, even: bool)->u32
    {
        let slots = footer ? .footers : .headers
        if first and .titlePage
        {
            return slots[cast(u64, PageVariant.First)]
        }

        let evenText = slots[cast(u64, PageVariant.Even)]
        return even and evenText ? evenText : slots[cast(u64, PageVariant.Default)]
    }

    mtd const textWidth()->s32 => Math.max(.width - .margins[1] - .margins[3], 720)
}

impl Page
{
    // Lays the page out as a sheet: the running texts keep their authored distance to the edges and give way to nothing,
    // and the body takes the room between them.
    mtd const append(output: *String, texts: [..] const String, notes: string, even: bool)
        where ends output.buffer
    {
        let section = ref .section
        let header  = section.running(false, .first, even)
        let footer  = section.running(true, .first, even)
        let top     = header ? Math.min(section.headerY, section.margins[0]) : section.margins[0]
        let bottom  = footer ? Math.min(section.footerY, section.margins[2]) : section.margins[2]
        deref output += "<div class=\"rtf-page\" style=\"position:relative;box-sizing:border-box;display:flex;flex-direction:column;margin-left:auto;margin-right:auto;"
        deref output += Format.toString("max-width:%px;min-height:%px;", pixels(section.width), pixels(section.height))
        deref output += Format.toString("padding:%px %px %px %px;\">", pixels(top), pixels(section.margins[3]), pixels(bottom), pixels(section.margins[1]))
        if header
        {
            deref output += Format.toString("<header style=\"flex:0 0 auto;min-height:%px;\">%</header>", pixels(section.margins[0] - top), texts[header - 1])
        }

        deref output += "<div style=\"width:100%;box-sizing:border-box;flex:1 0 auto;\">"
        deref output += .html
        deref output += "</div>"
        deref output += notes
        if footer
        {
            deref output += "<footer style=\"flex:0 0 auto;display:flex;flex-direction:column;justify-content:flex-end;"
            deref output += Format.toString("min-height:%px;\">", pixels(section.margins[2] - bottom))
            deref output += "<div style=\"width:100%;\">"
            deref output += texts[footer - 1]
            deref output += "</div></footer>"
        }

        deref output += "</div>"
    }
}
