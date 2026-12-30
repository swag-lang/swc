#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Rtf

using Core

enum Alignment
{
    Left
    Center
    Right
    Justify
}

enum LineStyle
{
    None
    Solid
    Double
    Dotted
    Dashed
}

// One authored edge of a paragraph, a cell or a table.
struct Edge
{
    style: LineStyle
    width: u32 = 15     // Twips.
    space: u32          // Points between the edge and the text of a paragraph.
    color: u32 = Swag.U32.Max
}

enum Side
{
    Top
    Left
    Bottom
    Right
}

const SideNames: [4] string = ["top", "left", "bottom", "right"]

enum TabAlignment: u8
{
    Left
    Center
    Right
    Decimal
    Bar
}

enum TabLeader: u8
{
    None
    Dot
    Hyphen
    Underscore
}

struct TabStop
{
    position:  s32
    alignment: TabAlignment
    leader:    TabLeader
}

// The page canvas measures eight stops in one paragraph.
const MaxTabStops = 8

enum Underline
{
    None
    Single
    Double
    Dotted
    Dashed
    Wavy
}

enum Script
{
    Normal
    Super
    Sub
}

enum Revision
{
    None
    Inserted
    Deleted
}

// Character formatting, which RTF scopes by groups. Every value is authored in full: a named style only repeats it.
struct CharFormat
{
    font:      u32 = Swag.U32.Max
    size:      u32 = 24     // Half-points.
    color:     u32 = Swag.U32.Max
    highlight: u32 = Swag.U32.Max
    spacing:   s32     // Twips between characters.
    rise:      s32     // Half-points above the baseline.
    author:    u32     // Entry of the revision table.
    link:      u32     // One past an entry of the link table, or 0.
    script:    Script
    underline: Underline
    revision:  Revision
    bold:      bool
    italic:    bool
    strike:    bool
    caps:      bool
    smallCaps: bool
    hidden:    bool
    commented: bool
}

struct ParagraphFormat
{
    alignment:    Alignment
    before:       s32 = -1
    after:        s32 = -1
    left:         s32
    right:        s32
    first:        s32
    line:         s32
    list:         u32     // The `\ls` override, or 0.
    level:        u32
    outline:      s32 = -1
    style:        u32 = Swag.U32.Max
    nesting:      u32 = 1     // The `\itap` depth of a paragraph inside a table.
    shading:      u32 = Swag.U32.Max
    tabCount:     u32
    tabs:         [MaxTabStops] TabStop
    edges:        [4] Edge
    multipleLine: bool
    indentSet:    bool     // The paragraph states its own indent, which a list level gives way to.
    inTable:      bool
    pageBefore:   bool
    rightToLeft:  bool
}

// A CSS number with at most two decimals.
func decimal(value: f64)->String => Format.toString("%", Math.round(value * 100) / 100)

func points(twips: s32)->String => decimal(cast(f64, twips) / 20)

func pixels(twips: s32)->String => decimal(cast(f64, twips) / 15)

impl Edge
{
    // Reads the style of an edge from one of the `\brdr` controls; the others leave it alone.
    mtd readStyle(word: string)->bool
    {
        switch word
        {
        case "brdrs", "brdrsh", "brdrframe", "brdrinset", "brdroutset", "brdremboss", "brdrengrave":
            .style = .Solid

        case "brdrth":
            .style = .Solid
            .width = Math.max(.width, 30)

        case "brdrhair":
            .style = .Solid
            .width = 5

        case "brdrdb", "brdrtriple", "brdrtnthsg", "brdrthtnsg", "brdrtnthtnsg", "brdrtnthmg",
             "brdrthtnmg", "brdrtnthtnmg", "brdrtnthlg", "brdrthtnlg", "brdrtnthtnlg", "brdrwavydb":
            .style = .Double

        case "brdrdot":
            .style = .Dotted

        case "brdrdash", "brdrdashsm", "brdrdashd", "brdrdashdd", "brdrdashdotstr", "brdrwavy":
            .style = .Dashed

        case "brdrnone", "brdrnil":
            .style = .None

        default:
            return false
        }

        return true
    }

    mtd const pixels()->f64
    {
        if .style == .None
        {
            return 0
        }

        return Math.max(cast(f64, .width) / 15, cast(f64, .style == .Double ? 3.0 : 1.0))
    }

    mtd const css(colors: [..] const String)->String
    {
        if .style == .None
        {
            return String.from("none")
        }

        let named        = .color < colors.count and not colors[.color].isEmpty()
        var line: string = "solid"
        switch .style
        {
        case .None, .Solid: break
        case .Double:       line = "double"
        case .Dotted:       line = "dotted"
        case .Dashed:       line = "dashed"
        }

        return Format.toString("%px % %", decimal(.pixels()), line, named ? Format.toString("#%", colors[.color]) : String.from("currentColor"))
    }
}

impl CharFormat
{
    // Applies a character control. Returns false when `word` is not one.
    mtd read(word: string, number: s32, hasNumber: bool)->bool
    {
        let enabled = not hasNumber or number != 0
        switch word
        {
        case "b":                 .bold = enabled
        case "i":                 .italic = enabled
        case "strike", "striked": .strike = enabled
        case "v":                 .hidden = enabled
        case "caps":              .caps = enabled
        case "scaps":             .smallCaps = enabled
        case "ulnone":            .underline = .None
        case "ul", "ulw", "ulth": .underline = enabled ? .Single : .None
        case "uldb":              .underline = enabled ? .Double : .None
        case "uld", "ulthd":      .underline = enabled ? .Dotted : .None

        case "uldash", "uldashd", "uldashdd", "ulldash",
             "ulthdash", "ulthdashd", "ulthdashdd", "ulthldash":
            .underline = enabled ? .Dashed : .None

        case "ulwave", "ulhwave", "ululdbwave": .underline = enabled ? .Wavy : .None
        case "super":      .script = enabled ? .Super : .Normal
        case "sub":        .script = enabled ? .Sub : .Normal
        case "nosupersub": .script = .Normal
        case "up":         .rise = hasNumber ? Math.clamp(number, 0, 200) : 6
        case "dn":         .rise = hasNumber ? -Math.clamp(number, 0, 200) : -6
        case "expndtw":    .spacing = Math.clamp(number, -1000, 1000)
        case "expnd":      .spacing = Math.clamp(number, -200, 200) * 5
        case "revised":    .revision = enabled ? .Inserted : .None
        case "deleted":    .revision = enabled ? .Deleted : .None
        case "revauth", "revauthdel": .author = cast(u32, Math.max(number, 0))
        default:           return false
        }

        return true
    }

    // The declarations that no element of its own carries. `paged` states a size against the page's twelve points.
    mtd const css(fonts: [..] const Font, colors: [..] const String)->String
    {
        var result: #returntype
        if .size != 24
        {
            result += Format.toString("font-size:%pt;", decimal(cast(f64, .size) / 2))
        }

        for ref font in fonts where font.id == .font
        {
            if font.codePage != SymbolPage and font.codePage != WingdingsPage
            {
                result += Format.toString("font-family:%;", font.stack())
            }

            break
        }

        let highlighted = .highlight < colors.count and not colors[.highlight].isEmpty()
        if .color < colors.count and not colors[.color].isEmpty()
        {
            result += Format.toString("color:#%;", colors[.color])
        }
        else if highlighted
        {
            // Automatic text takes a readable color over an authored highlight, as Word and Writer do.
            let value = catch StrConv.toU32(Format.toString("0x%", colors[.highlight])) orelse 0xFFFFFF_u32
            let luma  = ((value >> 16) & 255) * 299 + ((value >> 8) & 255) * 587 + (value & 255) * 114
            result += luma < 128000 ? "color:#FFFFFF;" : "color:#202024;"
        }

        if highlighted
        {
            result += Format.toString("background-color:#%;", colors[.highlight])
        }
        else if .commented
        {
            result += "background-color:rgba(255,196,0,0.25);"
        }

        if .spacing
        {
            result += Format.toString("letter-spacing:%pt;", points(.spacing))
        }

        if .rise and .script == .Normal
        {
            // The reading canvas shifts a baseline by its own step only.
            result += .rise > 0 ? "vertical-align:super;" : "vertical-align:sub;"
        }

        if .caps or .smallCaps
        {
            result += "text-transform:uppercase;"
        }

        switch .underline
        {
        case .None, .Single: break
        case .Double:        result += "text-decoration-line:underline;text-decoration-style:double;"
        case .Dotted:        result += "text-decoration-line:underline;text-decoration-style:dotted;"
        case .Dashed:        result += "text-decoration-line:underline;text-decoration-style:dashed;"
        case .Wavy:          result += "text-decoration-line:underline;text-decoration-style:wavy;"
        }

        return result
    }
}

impl ParagraphFormat
{
    mtd addTab(stop: TabStop)
    {
        if .tabCount == MaxTabStops
        {
            return
        }

        // Stops are kept in the order of their positions, whatever the order they were written in.
        var index = .tabCount
        while index and .tabs[index - 1].position > stop.position
        {
            .tabs[index] = .tabs[index - 1]
            index        -= 1
        }

        .tabs[index] = stop
        .tabCount    += 1
    }

    // The authored spacing of a paragraph. A sheet starts from paragraphs without margins and leaves out their zeros.
    mtd const css(paged: bool)->String
    {
        var result: #returntype
        var side = .alignment
        if .rightToLeft and side != .Center and side != .Justify
        {
            side = side == .Left ? .Right : .Left
        }

        switch side
        {
        case .Left:    break
        case .Center:  result += "text-align:center;"
        case .Right:   result += "text-align:right;"
        case .Justify: result += "text-align:justify;"
        }

        if .rightToLeft
        {
            result += "direction:rtl;"
        }

        if .before > 0 or (.before == 0 and not paged)
        {
            result += Format.toString("margin-top:%pt;", points(.before))
        }

        if .after > 0 or (.after == 0 and not paged)
        {
            result += Format.toString("margin-bottom:%pt;", points(.after))
        }

        if .left
        {
            result += Format.toString("margin-left:%pt;", points(.left))
        }

        if .right
        {
            result += Format.toString("margin-right:%pt;", points(.right))
        }

        if .first
        {
            result += Format.toString("text-indent:%pt;", points(.first))
        }

        if .line
        {
            if .multipleLine
            {
                result += Format.toString("line-height:%;", decimal(Math.abs(cast(f64, .line)) / 240))
            }
            else if .line > 0
            {
                result += Format.toString("line-height:max(1.2em,%pt);", points(.line))
            }
            else
            {
                result += Format.toString("line-height:%pt;", points(-.line))
            }
        }

        return result
    }

    // The ruler that places the tab characters of the paragraph, measured from the text margin.
    mtd const tabRuler(defaultStop: s32)->String
    {
        var result     = Format.toString("tab-size:%pt;-swc-tab-origin:%pt;", points(defaultStop), points(-.left))
        var stops: String
        let alignments = ["left", "center", "right", "decimal", "bar"]
        let leaders    = ["", " dot", " hyphen", " underscore"]
        for index in .tabCount
        {
            let stop = ref .tabs[index]
            stops += stops.isEmpty() ? "" : ","
            stops += Format.toString("%pt %", points(stop.position), alignments[cast(u64, stop.alignment)])
            stops += leaders[cast(u64, stop.leader)]
        }

        // The text of a hanging paragraph starts at its indent, which the first tab therefore reaches.
        if .first < 0 and .left > 0
        {
            stops += stops.isEmpty() ? "" : ","
            stops += Format.toString("%pt left", points(.left))
        }

        if not stops.isEmpty()
        {
            result += Format.toString("-swc-tab-stops:%;", stops)
        }

        return result
    }

    mtd const isBoxed()->bool
    {
        for ref edge in .edges where edge.style != .None
        {
            return true
        }

        return .shading != Swag.U32.Max
    }

    // The rules and the fill that neighbouring paragraphs share when they are authored alike.
    mtd const boxCss(colors: [..] const String)->String
    {
        var result: #returntype
        for name, index in SideNames where .edges[index].style != .None
        {
            result += Format.toString("border-%:%;", name, .edges[index].css(colors))
            result += Format.toString("padding-%:%pt;", name, .edges[index].space)
        }

        if .shading < colors.count and not colors[.shading].isEmpty()
        {
            result += Format.toString("background-color:#%;", colors[.shading])
        }

        if .left
        {
            result += Format.toString("margin-left:%pt;", points(.left))
        }

        if .right
        {
            result += Format.toString("margin-right:%pt;", points(.right))
        }

        return result
    }
}
