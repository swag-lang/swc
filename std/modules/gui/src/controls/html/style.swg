#global internal

using Core, Pixel

// The box an element generates.
enum HtmlDisplay
{
    None
    Contents
    Block
    Inline
    InlineBlock
    ListItem
    Flex
    InlineFlex
    Grid
    InlineGrid
    Table
    TableCaption
    TableRowGroup
    TableRow
    TableCell
    TableColumnGroup
}

// How a box is placed relative to normal flow.
enum HtmlPosition
{
    Static
    Relative
    Absolute
    Fixed
    Sticky
}

// How a box treats the white space of its text.
enum HtmlWhiteSpace
{
    Normal
    NoWrap
    Pre
    PreWrap
    PreLine
}

enum HtmlTextAlign
{
    Start
    Left
    Right
    Center
    Justify
}

enum HtmlTextTransform
{
    None
    Uppercase
    Lowercase
    Capitalize
}

// Where a run may break inside a word.
enum HtmlWordBreak
{
    Normal
    BreakAll
    KeepAll
}

enum HtmlOverflow
{
    Visible
    Hidden
    Scroll
    Auto
}

enum HtmlBackgroundRepeat
{
    None
    Both
    Horizontal
    Vertical
}

// How the drawn size of a background picture is chosen.
enum HtmlBackgroundFit
{
    Lengths     // `backgroundWidth` and `backgroundHeight`, each automatic or authored.
    Cover       // The smallest size that leaves no part of the area bare.
    Contain     // The largest size that shows the whole picture.
}

// Where a picture stands along one axis. A percentage is a share of the room left beside it.
struct HtmlBackgroundOffset
{
    offset = HtmlLength{kind: .Pixels}
    fromEnd: bool     // The distance is measured from the right or the bottom edge.
}

enum HtmlBorderStyle
{
    None
    Solid
    Dashed
    Dotted
    Double
}

enum HtmlListStyleType
{
    None
    Disc
    Circle
    Square
    Decimal
    LowerAlpha
    UpperAlpha
    LowerRoman
    UpperRoman
}

enum HtmlFlexDirection
{
    Row
    RowReverse
    Column
    ColumnReverse
}

enum HtmlFlexWrap
{
    NoWrap
    Wrap
    WrapReverse
}

// Distribution along the main axis, and along the cross axis for `align-content`. Only the lines of the second one stretch.
enum HtmlJustify
{
    Stretch
    Start
    End
    Center
    SpaceBetween
    SpaceAround
    SpaceEvenly
}

// Alignment along the cross axis.
enum HtmlAlign
{
    Stretch
    Start
    End
    Center
    Baseline
}

enum HtmlBoxSizing
{
    ContentBox
    BorderBox
}

enum HtmlVerticalAlign
{
    Baseline
    Top
    Middle
    Bottom
    Sub
    Super
    TextTop
    TextBottom
    Offset     // The distance in `verticalOffset` above the baseline.
}

// Which of the three faces a font stack asks for.
//
// A document names families the host does not carry, so the stack is reduced to the choice a
// themed application can actually honour.
enum HtmlFontFamilyKind
{
    Sans
    Serif
    Mono
    Cjk
}

#[Swag.EnumFlags]
enum HtmlTextDecoration
{
    None = 0
    Underline
    Overline
    LineThrough
}

enum HtmlTextDecorationStyle
{
    Solid
    Dotted
}

// The four sides of a box, in CSS order.
struct HtmlEdges
{
    top:    HtmlLength
    right:  HtmlLength
    bottom: HtmlLength
    left:   HtmlLength
}

// The width a border side has when none is written, which CSS names `medium`.
const HtmlMediumBorderWidth = 3.0_f32

// What a border property sets on the sides it names.
enum HtmlBorderPart
{
    All
    Width
    Style
    Color
}

// One border side, whose width is already in pixels because no border unit is relative to
// anything layout discovers.
struct HtmlBorderEdge
{
    width:    f32
    style:    HtmlBorderStyle
    color:    Color
    hasColor: bool
}

// The colors an element inherits from the host when the document names none.
struct HtmlStyleDefaults
{
    text:           Color
    faintText:      Color
    background:     Color
    codeBackground: Color
    link:           Color
    hotLink:        Color
    border:         Color
    selection:      Color
    fontSize:       f32 = 16
    monoFontSize:   f32 = 14
    chRatios:       [4] f32     // Advance of the digit zero per font family, as a share of the font size; 0 when unmeasured.
}

impl HtmlStyleDefaults
{
    // Returns the `ch` unit of a family as a share of the font size.
    mtd const chFor(kind: HtmlFontFamilyKind)->f32
    {
        let ratio = .chRatios[cast(u32, kind)]
        return ratio > 0 ? ratio : 0.5
    }
}

// Returns the colors a document inherits when it names none of its own.
func htmlStyleDefaults(theme: *Theme, colors: *const ThemeColors, documentStyle: HtmlStyle)->HtmlStyleDefaults
{
    var result: #returntype
    result.text           = colors.label_Text
    result.faintText      = colors.label_TextFaint
    result.background     = colors.view_Bk
    result.codeBackground = colors.edit_Bk
    result.link           = colors.url_Text
    result.border         = colors.edit_Border
    result.selection      = colors.edit_SelectedBk
    result.fontSize       = cast(f32, documentStyle.bodyFontSize)
    result.monoFontSize   = cast(f32, documentStyle.codeFontSize)

    // The `ch` unit is the advance of a zero in each face; the Cjk face keeps the half-em guess.
    for kind in 0 until 3
    {
        let font = kind == cast(s32, HtmlFontFamilyKind.Mono) ? theme.createDefaultFontFs(64) :
                   kind == cast(s32, HtmlFontFamilyKind.Serif) ? theme.createDefaultSerifFont(64) :
                   theme.createDefaultFont(64)
        let zero = Painter.measureStringSnapped("0", font, Swag.U64.Max, DefaultTextTabSize, 0, 1.0)
        result.chRatios[kind] = zero / 64
    }

    return result
}

// One exterior box shadow. An unset color follows the element's final text color.
struct HtmlBoxShadow
{
    offset:   Math.Point
    blur:     f32
    spread:   f32
    color:    Color
    hasColor: bool
}

impl HtmlBoxShadow
{
    // The falloff is centered on the edge of the shadow shape.
    mtd const fringe()->f32 => .blur

    // A positive spread preserves a square corner and curves a small radius gradually.
    mtd const spreadRadius(radius: f32)->f32
    {
        if .spread > 0 and radius < .spread
        {
            let gap = 1 - radius / .spread
            return radius + .spread * (1 - gap * gap * gap)
        }

        return Math.max(radius + .spread, 0)
    }

    mtd const shape(rect: Math.Rectangle)->Math.Rectangle
    {
        var result = rect
        result.offset(.offset.x, .offset.y)
        result.inflate(.spread)
        return result
    }

    mtd const inkBounds(rect: Math.Rectangle)->Math.Rectangle
    {
        if rect.isEmpty() or (.blur == 0 and .spread <= 0 and .offset.x == 0 and .offset.y == 0)
        {
            return {}
        }

        var result = .shape(rect)
        if result.isEmpty()
        {
            return {}
        }

        result.inflate(.fringe())
        if not Math.isFinite(result.x) or
           not Math.isFinite(result.right()) or
           not Math.isFinite(result.y) or
           not Math.isFinite(result.bottom())
        {
            return {}
        }

        return result
    }
}

// Every property the engine resolves for one element.
//
// How the text that follows a tab sits against the stop the tab reaches.
enum HtmlTabKind
{
    Left
    Right
    Center
    Decimal
    Bar     // Not a tab position: a vertical rule on every line of the block.
}

// What fills the space a tab leaves.
enum HtmlTabLeader: u8
{
    None
    Dot
    Hyphen
    Underscore
}

// One tab stop of a block, measured from the origin of its tab ruler.
struct HtmlTabStop
{
    position: f32
    kind:     HtmlTabKind
    leader:   HtmlTabLeader
}

const HtmlTabStopLimit = 8

// The value is flat and copyable: a child starts from its parent's, which is what inheritance
// means, and the cascade then overwrites what the document says.
struct HtmlComputedStyle
{
    display:    HtmlDisplay = .Inline
    position:   HtmlPosition
    boxSizing:  HtmlBoxSizing
    floatLeft:  bool
    floatRight: bool
    clearLeft:  bool
    clearRight: bool
    tableFixed: bool     // The declared column widths of a table win over the content of its cells.

    // Inherited.
    color:                   Color
    fontSize:                f32 = 16
    fontWeight:              u32 = 400
    italic:                  bool
    fontFamily:              HtmlFontFamilyKind
    fontFace:                String
    fontAuthor:              u32 = HtmlNoNode     // A family the document's own `@font-face` rules provide.
    authorFace:              HtmlFontChoice
    lineHeight                   = HtmlLength.auto()
    letterSpacing:           f32
    wordSpacing:             f32
    tabStops:                [HtmlTabStopLimit] HtmlTabStop
    tabStopCount:            u32
    tabSize:                 f32
    tabOrigin:               f32
    rightToLeft:             bool
    textAlign:               HtmlTextAlign
    textTransform:           HtmlTextTransform
    textIndent:              HtmlLength
    whiteSpace:              HtmlWhiteSpace
    overflowWrap:            bool
    wordBreak:               HtmlWordBreak
    listStyleType:           HtmlListStyleType = .Disc
    listStyleInside:         bool
    visible                      = true
    hoverVisibility:         u32 = HtmlNoNode
    cursorPointer:           bool
    textDecoration               = HtmlTextDecoration.None
    textDecorationColor:     Color
    hasDecorationColor:      bool
    textDecorationStyle:     HtmlTextDecorationStyle
    textDecorationThickness: f32
    textUnderlineOffset:     f32

    // Not inherited.
    background:           Color
    backgroundImage:      u32 = HtmlNoNode
    backgroundRepeat          = HtmlBackgroundRepeat.Both
    backgroundFit:        HtmlBackgroundFit
    backgroundWidth           = HtmlLength.auto()
    backgroundHeight          = HtmlLength.auto()
    backgroundLayer:      u32      // The rank of the picture among the layers its declaration lists.
    gradientBehind:       bool     // The picture is listed before the gradient, so it covers it.
    backgroundX:          HtmlBackgroundOffset
    backgroundY:          HtmlBackgroundOffset
    margin:               HtmlEdges
    padding:              HtmlEdges
    flowRoot:             bool     // `display: flow-root`: a block that starts a formatting context.
    borderTop:            HtmlBorderEdge
    borderRight:          HtmlBorderEdge
    borderBottom:         HtmlBorderEdge
    borderLeft:           HtmlBorderEdge
    radiusTopLeft:        f32
    radiusTopRight:       f32
    radiusBottomRight:    f32
    radiusBottomLeft:     f32
    boxShadow:            u32 = HtmlNoNode
    width                     = HtmlLength.auto()
    height                    = HtmlLength.auto()
    minWidth                  = HtmlLength.auto()
    maxWidth                  = HtmlLength.auto()
    minHeight                 = HtmlLength.auto()
    maxHeight                 = HtmlLength.auto()
    scrollMarginTop:      HtmlLength
    inset                     = HtmlEdges.auto()
    overflowX:            HtmlOverflow
    overflowY:            HtmlOverflow
    textOverflowEllipsis: bool
    opacity:              f32 = 1
    zIndex:               s32
    verticalAlign:        HtmlVerticalAlign
    verticalOffset:       HtmlLength     // A percentage is a share of the line height.

    flexDirection: HtmlFlexDirection
    flexWrap:      HtmlFlexWrap
    justifyContent     = HtmlJustify.Start
    alignItems         = HtmlAlign.Stretch
    alignSelf          = HtmlAlign.Stretch
    hasAlignSelf:  bool
    alignContent       = HtmlJustify.Stretch
    rowGap:        HtmlLength
    columnGap:     HtmlLength
    flexGrow:      f32
    flexShrink:    f32 = 1
    flexBasis          = HtmlLength.auto()
    order:         s32

    // Grid tracks live in the value pool, because their count varies.
    gridColumnFirst: u32
    gridColumnCount: u32
    gridRowFirst:    u32
    gridRowCount:    u32
    gridTemplate:    u32 = HtmlNoNode
    gridArea:        u32 = HtmlNoNode
    gridColumn:      s32
    gridRow:         s32

    // Generated content, for the boxes a pseudo-element selector creates.
    content:    u32 = HtmlNoNode
    hasContent: bool

    // Masks remain an unsupported image operation. A polygonal clip path is kept separately so
    // the painter can cut ordinary fills and outlines instead of dropping the decorated box.
    masked:    bool
    clipPath:  u32 = HtmlNoNode
    maskImage: u32 = HtmlNoNode     // The `url()` of a mask, whose alpha shapes the background color.
    gradient:  u32 = HtmlNoNode     // The text of a `linear-gradient()` painted over the background color.

    transform:       u32 = HtmlNoNode
    transformOrigin: u32 = HtmlNoNode
}

impl HtmlEdges
{
    mtd setAll(length: HtmlLength)
    {
        .top    = length
        .right  = length
        .bottom = length
        .left   = length
    }

    // Returns automatic offsets for all four sides of a statically placed box.
    //
    // These are the initial CSS `inset` values before the document supplies a declaration.
    #[ConstExpr]
    public func auto()->HtmlEdges => {HtmlLength.auto(), HtmlLength.auto(), HtmlLength.auto(), HtmlLength.auto()}
}

impl HtmlComputedStyle
{
    // Builds the style the root inherits from, which is what the host theme decides.
    func fromDefaults(defaults: HtmlStyleDefaults)->HtmlComputedStyle
    {
        var result: #returntype
        result.color    = defaults.text
        result.fontSize = defaults.fontSize
        result.display  = .Block
        return result
    }

    // Copies the properties a child receives without asking for them.
    func inherited(parent: HtmlComputedStyle)->HtmlComputedStyle
    {
        with var result: #returntype
        {
            .color                   = parent.color
            .fontSize                = parent.fontSize
            .fontWeight              = parent.fontWeight
            .italic                  = parent.italic
            .fontFamily              = parent.fontFamily
            .fontFace                = parent.fontFace
            .fontAuthor              = parent.fontAuthor
            .authorFace              = parent.authorFace
            .lineHeight              = parent.lineHeight
            .letterSpacing           = parent.letterSpacing
            .wordSpacing             = parent.wordSpacing
            .tabStops                = parent.tabStops
            .tabStopCount            = parent.tabStopCount
            .tabSize                 = parent.tabSize
            .tabOrigin               = parent.tabOrigin
            .rightToLeft             = parent.rightToLeft
            .textAlign               = parent.textAlign
            .textTransform           = parent.textTransform
            .textIndent              = parent.textIndent
            .whiteSpace              = parent.whiteSpace
            .overflowWrap            = parent.overflowWrap
            .wordBreak               = parent.wordBreak
            .listStyleType           = parent.listStyleType
            .listStyleInside         = parent.listStyleInside
            .visible                 = parent.visible
            .hoverVisibility         = parent.hoverVisibility
            .cursorPointer           = parent.cursorPointer
            .textDecoration          = parent.textDecoration
            .textDecorationColor     = parent.textDecorationColor
            .hasDecorationColor      = parent.hasDecorationColor
            .textDecorationStyle     = parent.textDecorationStyle
            .textDecorationThickness = parent.textDecorationThickness
            .textUnderlineOffset     = parent.textUnderlineOffset
        }

        return result
    }

    // Reports whether the box takes part in an inline formatting context.
    mtd const isInlineLevel()->bool
    {
        switch .display
        {
        case .Inline, .InlineBlock, .InlineFlex, .InlineGrid: return true
        default: return false
        }
    }

    // Reports whether the box lays its own children out, rather than contributing text to the
    // line boxes of the block that contains it.
    mtd const isBlockContainer()->bool
    {
        switch .display
        {
        case .Inline, .None, .Contents: return false
        default: return true
        }
    }

    mtd const isFlexContainer()->bool => .display == .Flex or .display == .InlineFlex

    mtd const isGridContainer()->bool => .display == .Grid or .display == .InlineGrid

    // Both the CSS property and the HTML presentational hint accept these directions.
    mtd setDirection(value: string)
    {
        if Utf8.compare(value, "rtl", .Latin1NoCase) == 0
        {
            .rightToLeft = true
        }
        else if Utf8.compare(value, "ltr", .Latin1NoCase) == 0
        {
            .rightToLeft = false
        }
    }

    // Reports whether the box is taken out of the normal flow of its parent.
    mtd const isOutOfFlow()->bool => .position == .Absolute or .position == .Fixed

    // Reports whether the box takes room among its siblings, which a float does not.
    mtd const isInFlow()->bool => not .isOutOfFlow() and not .floatLeft and not .floatRight

    mtd const borderWidthX()->f32 => .borderLeft.width + .borderRight.width

    mtd const borderWidthY()->f32 => .borderTop.width + .borderBottom.width

    // Returns the line height in pixels for the element's own font size.
    mtd const resolvedLineHeight(_: *const HtmlValuePool, fontHeight: f32)->f32
    {
        switch .lineHeight.kind
        {
        case .Pixels: return .lineHeight.value

        // A unitless line height is stored as a percentage of the font size, which is how it
        // keeps meaning when a descendant changes its own size.
        case .Percent: return .lineHeight.value * .fontSize
        default:       return fontHeight
        }
    }
}

// Every declaration this engine understands.
//
// A property name is resolved once, when its stylesheet is parsed, and every element that
// selects the declaration then switches on an integer. A document of twenty thousand elements
// otherwise spends its style pass comparing the same strings over and over.
enum HtmlProperty
{
    Unknown
    Custom
    Display
    Position
    Color
    Background
    BackgroundColor
    BoxShadow
    BackgroundImage
    BackgroundRepeat
    BackgroundPosition
    BackgroundSize
    Opacity
    Mask
    MaskImage
    WebkitMask
    WebkitMaskImage
    ClipPath
    Transform
    TransformOrigin
    Visibility
    Font
    FontSize
    FontWeight
    FontStyle
    FontFamily
    LineHeight
    LetterSpacing
    WordSpacing
    TabStops
    TabSize
    TabOrigin
    OverflowWrap
    WordBreak
    LineBreak
    Direction
    TextAlign
    TextTransform
    TextIndent
    TextDecoration
    TextDecorationLine
    TextDecorationColor
    TextDecorationStyle
    TextDecorationThickness
    TextUnderlineOffset
    TextOverflow
    WhiteSpace
    VerticalAlign
    ListStyleType
    ListStylePosition
    ListStyle
    Cursor
    BoxSizing
    TableLayout
    Float
    Clear
    Margin
    MarginTop
    MarginRight
    MarginBottom
    MarginLeft
    MarginBlock
    MarginBlockStart
    MarginBlockEnd
    MarginInline
    MarginInlineStart
    MarginInlineEnd
    Padding
    PaddingTop
    PaddingRight
    PaddingBottom
    PaddingLeft
    PaddingBlock
    PaddingBlockStart
    PaddingBlockEnd
    PaddingInline
    PaddingInlineStart
    PaddingInlineEnd
    Border
    BorderTop
    BorderRight
    BorderBottom
    BorderLeft
    BorderWidth
    BorderTopWidth
    BorderRightWidth
    BorderBottomWidth
    BorderLeftWidth
    BorderStyle
    BorderTopStyle
    BorderRightStyle
    BorderBottomStyle
    BorderLeftStyle
    BorderColor
    BorderTopColor
    BorderRightColor
    BorderBottomColor
    BorderLeftColor
    BorderRadius
    BorderTopLeftRadius
    BorderTopRightRadius
    BorderBottomRightRadius
    BorderBottomLeftRadius
    Width
    Height
    MinWidth
    MaxWidth
    MinHeight
    MaxHeight
    ScrollMarginTop
    Top
    Right
    Bottom
    Left
    Inset
    ZIndex
    Order
    Overflow
    OverflowX
    OverflowY
    FlexDirection
    FlexWrap
    FlexFlow
    JustifyContent
    AlignContent
    AlignItems
    AlignSelf
    Flex
    FlexGrow
    FlexShrink
    FlexBasis
    Gap
    GridGap
    RowGap
    GridRowGap
    ColumnGap
    GridColumnGap
    GridTemplateColumns
    GridTemplateRows
    GridTemplateAreas
    GridArea
    GridColumn
    GridColumnStart
    GridRow
    GridRowStart
    Content
}

enum HtmlFontShorthandPhase
{
    All
    SizeOnly
    Remaining
}

// Resolves a declaration name to the property it sets.
func htmlPropertyFromName(name: string)->HtmlProperty
{
    switch name
    {
    case "display":                    return .Display
    case "position":                   return .Position
    case "color":                      return .Color
    case "background":                 return .Background
    case "background-color":           return .BackgroundColor
    case "box-shadow":                 return .BoxShadow
    case "background-image":           return .BackgroundImage
    case "background-repeat":          return .BackgroundRepeat
    case "background-position":        return .BackgroundPosition
    case "background-size":            return .BackgroundSize
    case "opacity":                    return .Opacity
    case "mask":                       return .Mask
    case "mask-image":                 return .MaskImage
    case "-webkit-mask":               return .WebkitMask
    case "-webkit-mask-image":         return .WebkitMaskImage
    case "clip-path":                  return .ClipPath
    case "transform":                  return .Transform
    case "transform-origin":           return .TransformOrigin
    case "visibility":                 return .Visibility
    case "font":                       return .Font
    case "font-size":                  return .FontSize
    case "font-weight":                return .FontWeight
    case "font-style":                 return .FontStyle
    case "font-family":                return .FontFamily
    case "line-height":                return .LineHeight
    case "letter-spacing":             return .LetterSpacing
    case "word-spacing":               return .WordSpacing
    case "-swc-tab-stops":             return .TabStops
    case "tab-size":                   return .TabSize
    case "-swc-tab-origin":            return .TabOrigin
    case "overflow-wrap", "word-wrap": return .OverflowWrap
    case "word-break":                 return .WordBreak
    case "line-break":                 return .LineBreak
    case "direction":                  return .Direction
    case "text-align":                 return .TextAlign
    case "text-transform":             return .TextTransform
    case "text-indent":                return .TextIndent
    case "text-decoration":            return .TextDecoration
    case "text-decoration-line":       return .TextDecorationLine
    case "text-decoration-color":      return .TextDecorationColor
    case "text-decoration-style":      return .TextDecorationStyle
    case "text-decoration-thickness":  return .TextDecorationThickness
    case "text-underline-offset":      return .TextUnderlineOffset
    case "text-overflow":              return .TextOverflow
    case "white-space":                return .WhiteSpace
    case "vertical-align":             return .VerticalAlign
    case "list-style-type":            return .ListStyleType
    case "list-style-position":        return .ListStylePosition
    case "list-style":                 return .ListStyle
    case "cursor":                     return .Cursor
    case "box-sizing":                 return .BoxSizing
    case "table-layout":               return .TableLayout
    case "float":                      return .Float
    case "clear":                      return .Clear
    case "margin":                     return .Margin
    case "margin-top":                 return .MarginTop
    case "margin-right":               return .MarginRight
    case "margin-bottom":              return .MarginBottom
    case "margin-left":                return .MarginLeft
    case "margin-block":               return .MarginBlock
    case "margin-block-start":         return .MarginBlockStart
    case "margin-block-end":           return .MarginBlockEnd
    case "margin-inline":              return .MarginInline
    case "margin-inline-start":        return .MarginInlineStart
    case "margin-inline-end":          return .MarginInlineEnd
    case "padding":                    return .Padding
    case "padding-top":                return .PaddingTop
    case "padding-right":              return .PaddingRight
    case "padding-bottom":             return .PaddingBottom
    case "padding-left":               return .PaddingLeft
    case "padding-block":              return .PaddingBlock
    case "padding-block-start":        return .PaddingBlockStart
    case "padding-block-end":          return .PaddingBlockEnd
    case "padding-inline":             return .PaddingInline
    case "padding-inline-start":       return .PaddingInlineStart
    case "padding-inline-end":         return .PaddingInlineEnd
    case "border":                     return .Border
    case "border-top":                 return .BorderTop
    case "border-right":               return .BorderRight
    case "border-bottom":              return .BorderBottom
    case "border-left":                return .BorderLeft
    case "border-width":               return .BorderWidth
    case "border-top-width":           return .BorderTopWidth
    case "border-right-width":         return .BorderRightWidth
    case "border-bottom-width":        return .BorderBottomWidth
    case "border-left-width":          return .BorderLeftWidth
    case "border-style":               return .BorderStyle
    case "border-top-style":           return .BorderTopStyle
    case "border-right-style":         return .BorderRightStyle
    case "border-bottom-style":        return .BorderBottomStyle
    case "border-left-style":          return .BorderLeftStyle
    case "border-color":               return .BorderColor
    case "border-top-color":           return .BorderTopColor
    case "border-right-color":         return .BorderRightColor
    case "border-bottom-color":        return .BorderBottomColor
    case "border-left-color":          return .BorderLeftColor
    case "border-radius":              return .BorderRadius
    case "border-top-left-radius":     return .BorderTopLeftRadius
    case "border-top-right-radius":    return .BorderTopRightRadius
    case "border-bottom-right-radius": return .BorderBottomRightRadius
    case "border-bottom-left-radius":  return .BorderBottomLeftRadius
    case "width":                      return .Width
    case "height":                     return .Height
    case "min-width":                  return .MinWidth
    case "max-width":                  return .MaxWidth
    case "min-height":                 return .MinHeight
    case "max-height":                 return .MaxHeight
    case "scroll-margin-top":          return .ScrollMarginTop
    case "top":                        return .Top
    case "right":                      return .Right
    case "bottom":                     return .Bottom
    case "left":                       return .Left
    case "inset":                      return .Inset
    case "z-index":                    return .ZIndex
    case "order":                      return .Order
    case "overflow":                   return .Overflow
    case "overflow-x":                 return .OverflowX
    case "overflow-y":                 return .OverflowY
    case "flex-direction":             return .FlexDirection
    case "flex-wrap":                  return .FlexWrap
    case "flex-flow":                  return .FlexFlow
    case "justify-content":            return .JustifyContent
    case "align-content":              return .AlignContent
    case "align-items":                return .AlignItems
    case "align-self":                 return .AlignSelf
    case "flex":                       return .Flex
    case "flex-grow":                  return .FlexGrow
    case "flex-shrink":                return .FlexShrink
    case "flex-basis":                 return .FlexBasis
    case "gap":                        return .Gap
    case "grid-gap":                   return .GridGap
    case "row-gap":                    return .RowGap
    case "grid-row-gap":               return .GridRowGap
    case "column-gap":                 return .ColumnGap
    case "grid-column-gap":            return .GridColumnGap
    case "grid-template-columns":      return .GridTemplateColumns
    case "grid-template-rows":         return .GridTemplateRows
    case "grid-template-areas":        return .GridTemplateAreas
    case "grid-area":                  return .GridArea
    case "grid-column":                return .GridColumn
    case "grid-column-start":          return .GridColumnStart
    case "grid-row":                   return .GridRow
    case "grid-row-start":             return .GridRowStart
    case "content":                    return .Content
    }

    return .Unknown
}

// Returns the reference inside the first `url(...)` of a value, without quotes, or empty.
// Returns the `linear-gradient(...)` function a background value contains, or nothing.
func htmlGradientText(value: string)->string
{
    const Name = "linear-gradient("
    var start = 0_u64
    while start + Name.count <= value.count
    {
        if Utf8.compare(value[start until start + Name.count], Name, .Latin1NoCase) == 0
        {
            var depth = 0_u32
            var index = start + Name.count - 1
            while index < value.count
            {
                if value[index] == '('
                {
                    depth += 1
                }
                else if value[index] == ')'
                {
                    depth -= 1
                    if depth == 0
                    {
                        return value[start until index + 1]
                    }
                }

                index += 1
            }

            return ""
        }

        start += 1
    }

    return ""
}

func htmlCssUrl(value: string)->string
{
    let start = Utf8.indexOf(value, "url(")
    if start == Swag.U64.Max
    {
        return ""
    }

    var text = Latin1.trim(value[start + 4 to])
    if not text.count
    {
        return ""
    }

    let quote = text[0]
    if quote == '"' or quote == '\''
    {
        text = text[1 to]
        let end = Utf8.indexOf(text, quote)
        return end == Swag.U64.Max ? "" : text[0 until end]
    }

    let end = Utf8.indexOf(text, ')'_rune)
    return end == Swag.U64.Max ? "" : Latin1.trim(text[0 until end])
}

// What applying one declaration needs beyond the style it writes into.
struct HtmlDeclarationContext
{
    #[Swag.View]
    pool:     *HtmlValuePool
    length:   HtmlLengthContext
    defaults: HtmlStyleDefaults
    #[Swag.View]
    parent: maybe *const HtmlComputedStyle     // The parent's style, which `inherit` copies from.
    #[Swag.View]
    fonts: maybe *HtmlFontFaces     // The faces the document ships.
}

impl HtmlComputedStyle
{
    private mtd const length(value: string, context: *HtmlDeclarationContext)->struct { length: HtmlLength, matched: bool } => htmlParseLength(context.pool, value, context.length)

    // Applies a color declaration, resolving `currentColor` against the color already computed.
    private mtd readColor(value: string, target: *Color)->bool
    {
        let parsed = htmlParseColor(value)
        if not parsed.matched
        {
            return false
        }

        deref target = parsed.current ? .color : parsed.color
        return true
    }

    // Returns one border side, in CSS order from the top.
    private mtd borderSide(index: u32)->*HtmlBorderEdge
    {
        switch index
        {
        case 0:  return ref .borderTop
        case 1:  return ref .borderRight
        case 2:  return ref .borderBottom
        default: return ref .borderLeft
        }
    }

    // Gives the sides without a line the width that a later `border-style` alone draws at.
    mtd openBorders()
    {
        for index in 4_u32
        {
            let edge = .borderSide(index)
            if edge.style == .None
            {
                edge.width = HtmlMediumBorderWidth
            }
        }
    }

    // Settles the borders once the cascade has: a side without a line takes no room, and one that names no color of its own
    // has the element's final text color.
    mtd settleBorders()
    {
        for index in 4_u32
        {
            let edge = .borderSide(index)
            if edge.style == .None
            {
                edge.width = 0
            }

            if not edge.hasColor
            {
                edge.color = .color
            }
        }
    }

    // Reads the one, two, three, or four values of a box shorthand.
    private mtd edges(value: string, target: *HtmlEdges, context: *HtmlDeclarationContext)
    {
        let parts = htmlSplitValue(value)
        if parts.isEmpty()
        {
            return
        }

        var values: [4] HtmlLength
        for index in Math.min(parts.count, 4)
        {
            let parsed = .length(parts[index].toString(), context)
            values[index] = parsed.matched ? parsed.length : HtmlLength.pixels(0)
        }

        target.top    = values[0]
        target.right  = parts.count > 1 ? values[1] : values[0]
        target.bottom = parts.count > 2 ? values[2] : values[0]
        target.left   = parts.count > 3 ? values[3] : target.right
    }

    // The viewer lays out horizontal writing only. The block axis is top to bottom and the
    // inline axis follows the computed direction.
    private mtd inlineStart(edges: *HtmlEdges)->*HtmlLength => .rightToLeft ? ref edges.right : ref edges.left
    private mtd inlineEnd(edges: *HtmlEdges)->*HtmlLength   => .rightToLeft ? ref edges.left : ref edges.right

    private mtd logicalEdgeLength(value: string, context: *HtmlDeclarationContext, padding: bool)->struct {length: HtmlLength, matched: bool}
    {
        // A literal negative padding is invalid, while a calculation is clamped at use time.
        var parsed = htmlParseLength(context.pool, value, context.length, foldAbsoluteCalc: not padding)
        if not parsed.matched
        {
            return parsed
        }

        switch parsed.length.kind
        {
        case .Auto:
            parsed.matched = not padding

        case .Pixels, .Percent, .ViewportWidth, .ViewportHeight:
            parsed.matched = not padding or parsed.length.value >= 0

        case .Calc:
            if padding
            {
                let zero        = context.pool.addCalc({})
                let root        = cast(u32, parsed.length.value)
                let nonnegative = context.pool.addCalc({op: .Max, left: root, right: zero})
                parsed.length.value = cast(f32, nonnegative)
            }

        default:
            parsed.matched = false
        }

        return parsed
    }

    private mtd logicalEdge(value: string, edge: *HtmlLength, context: *HtmlDeclarationContext, padding = false)
    {
        let parsed = .logicalEdgeLength(value, context, padding)
        if parsed.matched
        {
            deref edge = parsed.length
        }
    }

    // A logical shorthand sets both sides together. A bad value leaves both sides alone.
    private mtd logicalAxis(value: string, start, end: *HtmlLength, context: *HtmlDeclarationContext, padding = false)
    {
        let parts = htmlSplitValue(value)
        if parts.isEmpty() or parts.count > 2
        {
            return
        }

        let first = .logicalEdgeLength(parts[0].toString(), context, padding)
        let last  = parts.count == 2 ? .logicalEdgeLength(parts[1].toString(), context, padding) : first
        if first.matched and last.matched
        {
            deref start = first.length
            deref end   = last.length
        }
    }

    private func borderStyle(value: string)->struct { style: HtmlBorderStyle, matched: bool }
    {
        var result: #returntype
        result.matched = true
        switch value
        {
        case "none", "hidden": result.style = .None
        case "solid":          result.style = .Solid
        case "dashed":         result.style = .Dashed
        case "dotted":         result.style = .Dotted
        case "double":         result.style = .Double
        case "groove", "ridge", "inset", "outset": result.style = .Solid
        default:               result.matched = false
        }

        return result
    }

    // Returns the sides and the part of them that a border property sets.
    private func borderTarget(property: HtmlProperty)->struct { first: u32, count: u32, part: HtmlBorderPart }
    {
        switch property
        {
        case .Border:            return {0, 4, .All}
        case .BorderTop:         return {0, 1, .All}
        case .BorderRight:       return {1, 1, .All}
        case .BorderBottom:      return {2, 1, .All}
        case .BorderLeft:        return {3, 1, .All}
        case .BorderWidth:       return {0, 4, .Width}
        case .BorderTopWidth:    return {0, 1, .Width}
        case .BorderRightWidth:  return {1, 1, .Width}
        case .BorderBottomWidth: return {2, 1, .Width}
        case .BorderLeftWidth:   return {3, 1, .Width}
        case .BorderStyle:       return {0, 4, .Style}
        case .BorderTopStyle:    return {0, 1, .Style}
        case .BorderRightStyle:  return {1, 1, .Style}
        case .BorderBottomStyle: return {2, 1, .Style}
        case .BorderLeftStyle:   return {3, 1, .Style}
        case .BorderColor:       return {0, 4, .Color}
        case .BorderTopColor:    return {0, 1, .Color}
        case .BorderRightColor:  return {1, 1, .Color}
        case .BorderBottomColor: return {2, 1, .Color}
        case .BorderLeftColor:   return {3, 1, .Color}
        default:                 return {0, 0, .All}
        }
    }

    // Copies one part of a border side.
    private func copyBorder(target: *HtmlBorderEdge, source: *const HtmlBorderEdge, part: HtmlBorderPart)
    {
        if part == .All or part == .Width
        {
            target.width = source.width
        }

        if part == .All or part == .Style
        {
            target.style = source.style
        }

        if part == .All or part == .Color
        {
            target.color    = source.color
            target.hasColor = source.hasColor
        }
    }

    // Reads one component of a border side into `edge`, and returns which part it is, or `All` for none.
    private mtd const readBorderPart(value: string, edge: *HtmlBorderEdge, context: *HtmlDeclarationContext)->HtmlBorderPart
    {
        let style = HtmlComputedStyle.borderStyle(value)
        if style.matched
        {
            edge.style = style.style
            return .Style
        }

        let width = .borderLength(value, context)
        if width.matched
        {
            edge.width = width.width
            return .Width
        }

        // `currentColor` follows the final text color, which `settleBorders` knows.
        let color = htmlParseColor(value)
        if color.matched
        {
            edge.color    = color.color
            edge.hasColor = not color.current
            return .Color
        }

        return .All
    }

    // Applies any border property. A value with one wrong component changes nothing.
    private mtd applyBorder(property: HtmlProperty, value: string, context: *HtmlDeclarationContext)
    {
        let target = HtmlComputedStyle.borderTarget(property)
        var sides: [4] HtmlBorderEdge
        for ref side in sides
        {
            side.width = HtmlMediumBorderWidth
        }

        let parts = htmlSplitValue(value)
        switch value
        {
        case "initial", "unset", "revert", "revert-layer":
            break

        case "inherit":
            if context.parent
            {
                var parent = deref context.parent
                for index in 4_u32
                {
                    sides[index] = deref parent.borderSide(index)
                }
            }

        default:
            if target.part == .All
            {
                // The three components come in any order, each at most once. The sides share them.
                var seen: [4] bool
                for part in parts
                {
                    let kind = .readBorderPart(part.toString(), ref sides[0], context)
                    if kind == .All or seen[cast(u32, kind)]
                    {
                        return
                    }

                    seen[cast(u32, kind)] = true
                }

                if parts.isEmpty()
                {
                    return
                }

                sides[1] = sides[0]
                sides[2] = sides[0]
                sides[3] = sides[0]
            }
            else
            {
                if parts.isEmpty() or parts.count > target.count
                {
                    return
                }

                for part, index in parts
                {
                    if .readBorderPart(part.toString(), ref sides[index], context) != target.part
                    {
                        return
                    }
                }

                // A missing value repeats the one of the opposite side, or the first one.
                if target.count == 4
                {
                    if parts.count < 2
                    {
                        sides[1] = sides[0]
                    }

                    if parts.count < 3
                    {
                        sides[2] = sides[0]
                    }

                    if parts.count < 4
                    {
                        sides[3] = sides[1]
                    }
                }
                else
                {
                    sides[target.first] = sides[0]
                }
            }
        }

        for index in target.count
        {
            let side = target.first + index
            HtmlComputedStyle.copyBorder(.borderSide(side), ref sides[side], target.part)
        }
    }

    // A border width in pixels. Viewport units resolve against the viewport the style is computed for.
    private mtd const borderLength(value: string, context: *HtmlDeclarationContext)->struct { width: f32, matched: bool }
    {
        switch value
        {
        case "thin":   return {1, true}
        case "medium": return {HtmlMediumBorderWidth, true}
        case "thick":  return {5, true}
        }

        let parsed = .length(value, context)
        if parsed.matched and
           (parsed.length.kind == .Pixels or
            parsed.length.kind == .ViewportWidth or
            parsed.length.kind == .ViewportHeight)
        {
            let width = parsed.length.resolve(context.pool, context.length)
            return {width, width >= 0}
        }

        return {0, false}
    }

    // Retains the first picture and the first gradient among the layers of a declaration.
    private mtd setBackgroundImage(value: string, context: *HtmlDeclarationContext)
    {
        let gradient = htmlGradientText(value)
        let url      = htmlCssUrl(value)
        .gradient        = gradient.count ? context.pool.addString(gradient) : HtmlNoNode
        .backgroundImage = url.count ? context.pool.addString(url) : HtmlNoNode
        .backgroundLayer = 0
        .gradientBehind  = false
        if not url.count
        {
            return
        }

        for layer, index in htmlSplitValue(value, ','_u8)
        {
            if htmlCssUrl(layer.toString()).count
            {
                .backgroundLayer = cast(u32, index)
                .gradientBehind  = gradient.count != 0 and not htmlGradientText(value[until Utf8.indexOf(value, url)]).count
                break
            }
        }
    }

    // Returns the part of a layered placement value that applies to the picture. A list shorter
    // than the layers starts over.
    private mtd const backgroundLayerOf(value: string)->String
    {
        let layers = htmlSplitValue(value, ','_u8)
        return layers.count ? layers[.backgroundLayer % layers.count] : {}
    }

    // Applies the placement parts of the `background` shorthand, which resets the ones it omits.
    //
    // Only one picture is drawn, so the placement is read from the layer that names it.
    private mtd setBackgroundPlacement(value: string, context: *HtmlDeclarationContext)
    {
        .backgroundRepeat = .Both
        .backgroundFit    = .Lengths
        .backgroundWidth  = HtmlLength.auto()
        .backgroundHeight = HtmlLength.auto()
        .backgroundX      = {}
        .backgroundY      = {}
        for layer in htmlSplitValue(value, ','_u8) where htmlCssUrl(layer.toString()).count
        {
            var placement: String
            var size:      String
            var repeats:   String
            var sized:     bool
            for part in htmlSplitValue(layer.toString())
            {
                let lower = String.from(part.toString()).toLower()
                if Utf8.startsWith(lower.toString(), "url(") or .isBackgroundKeyword(lower.toString())
                {
                    continue
                }

                if Utf8.contains(lower.toString(), "repeat") or lower == "space" or lower == "round"
                {
                    repeats += lower.toString()
                    repeats += " "
                    continue
                }

                // The size follows the position after a slash, spaced or not.
                let slash = Utf8.indexOf(lower.toString(), '/'_rune)
                let from  = slash == Swag.U64.Max or Utf8.contains(lower.toString(), '('_rune) ? lower.count : slash
                if from
                {
                    let target = sized ? ref size : ref placement
                    deref target += lower.toString()[until from]
                    deref target += " "
                }

                if from < lower.count
                {
                    sized = true
                    size  += lower.toString()[from + 1 to]
                    size  += " "
                }
            }

            .setBackgroundRepeat(Latin1.trim(repeats.toString()))
            .setBackgroundPosition(Latin1.trim(placement.toString()), context)
            .setBackgroundSize(Latin1.trim(size.toString()), context)
            return
        }
    }

    // Reports whether a part of the `background` shorthand says nothing about placement.
    private func isBackgroundKeyword(part: string)->bool
    {
        switch part
        {
        case "scroll", "fixed", "local", "border-box", "padding-box",
             "content-box", "text", "none", "transparent":
            return true

        default: return htmlParseColor(part).matched
        }
    }

    // Applies one or two axes, each a keyword, a length, or an edge followed by its distance. A
    // value outside the grammar leaves the cascade intact.
    private mtd setBackgroundPosition(value: string, context: *HtmlDeclarationContext)
    {
        let lower = String.from(value).toLower()
        let parts = htmlSplitValue(lower.toString())
        if not parts.count or parts.count > 4
        {
            return
        }

        var x = HtmlBackgroundOffset{offset: HtmlLength.percent(0.5)}
        var y = HtmlBackgroundOffset{offset: HtmlLength.percent(0.5)}
        var hasX:  bool
        var hasY:  bool
        var index: u64
        while index < parts.count
        {
            let word = parts[index].toString()
            index += 1
            switch word
            {
            case "center":
                if hasX
                {
                    hasY = true
                }

                hasX = true

            case "left", "right", "top", "bottom":
                let horizontal = word == "left" or word == "right"
                let axis       = horizontal ? ref x : ref y
                axis.offset  = HtmlLength.pixels(0)
                axis.fromEnd = word == "right" or word == "bottom"
                hasX         = hasX or horizontal
                hasY         = hasY or not horizontal

                // An edge followed by a distance only exists in the longer forms.
                if parts.count > 2 and index < parts.count
                {
                    let distance = .length(parts[index].toString(), context)
                    if distance.matched
                    {
                        index       += 1
                        axis.offset = distance.length
                    }
                }

            default:
                let parsed = .length(word, context)
                if not parsed.matched or parsed.length.isAuto() or parsed.length.isNone() or hasX and hasY
                {
                    return
                }

                let axis = hasX ? ref y : ref x
                axis.offset  = parsed.length
                axis.fromEnd = false
                hasY         = hasX
                hasX         = true
            }
        }

        .backgroundX = x
        .backgroundY = y
    }

    private mtd setBackgroundSize(value: string, context: *HtmlDeclarationContext)
    {
        let lower = String.from(value).toLower()
        if lower == "cover" or lower == "contain"
        {
            .backgroundFit = lower == "cover" ? HtmlBackgroundFit.Cover : HtmlBackgroundFit.Contain
            return
        }

        let parts = htmlSplitValue(lower.toString())
        if not parts.count or parts.count > 2
        {
            return
        }

        let width  = .length(parts[0].toString(), context)
        let height = .length(parts.count == 2 ? parts[1].toString() : "auto", context)
        if width.matched and height.matched
        {
            .backgroundFit    = .Lengths
            .backgroundWidth  = width.length
            .backgroundHeight = height.length
        }
    }

    private mtd setBackgroundRepeat(value: string)
    {
        let lower = String.from(value).toLower()
        let parts = htmlSplitValue(lower.toString())
        if parts.count == 1
        {
            switch parts[0].toString()
            {
            case "repeat":    .backgroundRepeat = .Both
            case "repeat-x":  .backgroundRepeat = .Horizontal
            case "repeat-y":  .backgroundRepeat = .Vertical
            case "no-repeat": .backgroundRepeat = .None
            }
        }
        else if parts.count == 2
        {
            let x = parts[0].toString()
            let y = parts[1].toString()
            if (x == "repeat" or x == "no-repeat") and (y == "repeat" or y == "no-repeat")
            {
                if x == "repeat"
                {
                    .backgroundRepeat = y == "repeat" ? .Both : .Horizontal
                }
                else
                {
                    .backgroundRepeat = y == "repeat" ? .Vertical : .None
                }
            }
        }
    }

    // Accepts one outset shadow. An invalid or unsupported declaration leaves the cascade intact.
    private mtd setBoxShadow(value: string, context: *HtmlDeclarationContext)
    {
        if Utf8.compare(value, "none", .Latin1NoCase) == 0
        {
            .boxShadow = HtmlNoNode
            return
        }

        let parts = htmlSplitValue(value)
        if parts.count < 2 or parts.count > 5
        {
            return
        }

        var lengths:      [4] f32
        var count:        u64
        var shadow:       HtmlBoxShadow
        var sawColor:     bool
        var leadingColor: bool
        for part in parts
        {
            let text = part.toString()
            let ink  = htmlParseColor(text)
            if ink.matched
            {
                if sawColor
                {
                    return
                }

                sawColor        = true
                leadingColor    = not count
                shadow.hasColor = not ink.current
                shadow.color    = ink.color
                continue
            }

            if count == lengths.count or (sawColor and not leadingColor)
            {
                return
            }

            let parsed = .length(text, context)
            if not parsed.matched or not parsed.length.isDefinite(context.pool, false)
            {
                return
            }

            let scalar = htmlParseNumber(text)
            if scalar.eat == text.count and scalar.value != 0
            {
                return
            }

            let pixels = parsed.length.resolve(context.pool, context.length)
            if not Math.isFinite(pixels)
            {
                return
            }

            lengths[count] = pixels
            count += 1
        }

        if count < 2 or lengths[2] < 0
        {
            return
        }

        shadow.offset = {lengths[0], lengths[1]}
        shadow.blur   = lengths[2]
        shadow.spread = lengths[3]
        .boxShadow    = cast(u32, context.pool.boxShadows.count)
        context.pool.boxShadows.add(shadow)
    }

    // Applies the four corner radii of a `border-radius` shorthand, ignoring the elliptical form
    // behind a slash because the painter draws circular corners.
    private mtd borderRadius(value: string, context: *HtmlDeclarationContext)
    {
        let slash = Utf8.indexOf(value, '/'_rune)
        let text  = slash == Swag.U64.Max ? value : value[0 until slash]
        let parts = htmlSplitValue(text)
        if parts.isEmpty()
        {
            return
        }

        var corners: [4] f32
        for index in Math.min(parts.count, 4)
        {
            let parsed = .length(parts[index].toString(), context)
            corners[index] = parsed.matched ? parsed.length.resolve(context.pool, context.length) : 0
        }

        .radiusTopLeft     = corners[0]
        .radiusTopRight    = parts.count > 1 ? corners[1] : corners[0]
        .radiusBottomRight = parts.count > 2 ? corners[2] : corners[0]
        .radiusBottomLeft  = parts.count > 3 ? corners[3] : .radiusTopRight
    }

    private func justify(value: string)->struct { value: HtmlJustify, matched: bool }
    {
        var result: #returntype
        result.matched = true
        switch value
        {
        case "flex-start", "start", "left": result.value = .Start
        case "stretch", "normal":           result.value = .Stretch
        case "flex-end", "end", "right":    result.value = .End
        case "center":                      result.value = .Center
        case "space-between":               result.value = .SpaceBetween
        case "space-around":                result.value = .SpaceAround
        case "space-evenly":                result.value = .SpaceEvenly
        default:                            result.matched = false
        }

        return result
    }

    private func align(value: string)->struct { value: HtmlAlign, matched: bool }
    {
        var result: #returntype
        result.matched = true
        switch value
        {
        case "stretch", "normal", "auto":         result.value = .Stretch
        case "flex-start", "start", "self-start": result.value = .Start
        case "flex-end", "end", "self-end":       result.value = .End
        case "center":                            result.value = .Center
        case "baseline", "first baseline", "last baseline": result.value = .Baseline
        default:                                  result.matched = false
        }

        return result
    }

    // Reads a font stack and keeps the first family the host can honour.
    // A family the document ships wins over an installed one of the same name; the rest of the list
    // still names the generic family that measures and stands in for it.
    private func resolveFontFamily(value: string, fonts: maybe *HtmlFontFaces)->struct { kind: HtmlFontFamilyKind, face: String, author: u32, matched: bool }
    {
        var result: #returntype
        result.author = HtmlNoNode
        let families = htmlSplitValue(value, ','_u8)
        for family in families
        {
            let name = htmlFontFamilyName(family.toString())
            if fonts and result.author == HtmlNoNode
            {
                result.author = fonts.familyIndex(name)
                if result.author != HtmlNoNode
                {
                    result.matched = true
                }
            }

            let folded = String.from(name).toLower()
            switch folded.toString()
            {
            case "monospace", "ui-monospace", "consolas", "menlo",
                 "courier", "courier new", "cascadia mono", "cascadia code",
                 "sfmono-regular", "dejavu sans mono", "liberation mono":
                result.kind    = .Mono
                result.matched = true
                return result

            case "serif", "ui-serif", "georgia", "times", "times new roman", "cambria", "garamond":
                result.kind = .Serif
                if folded.toString() != "serif" and folded.toString() != "ui-serif"
                {
                    result.face = String.from(name)
                }

                result.matched = true
                return result

            case "sans-serif", "ui-sans-serif", "system-ui", "-apple-system", "segoe ui",
                 "roboto", "arial-regular", "helvetica", "helvetica neue", "inter", "noto sans":
                result.kind    = .Sans
                result.matched = true
                return result

            case "cjk", "cjk-sans", "yu gothic", "yu gothic ui",
                 "meiryo", "hiragino sans", "hiragino kaku gothic":
                result.kind    = .Cjk
                result.matched = true
                return result
            }
        }

        return result
    }

    // Applies the `font` shorthand: `[style weight] size[/line-height] family-list`. A system
    // keyword (`caption`, `menu`, ...) names a host font and leaves the style untouched, and a
    // text without a recognizable size is not this grammar at all.
    private mtd fontShorthand(value: string, context: *HtmlDeclarationContext, phase: HtmlFontShorthandPhase)
    {
        let parts = htmlSplitValue(value)

        // The size is the first part that reads as a length, a size keyword, or a size with an
        // attached `/line-height`. A bare number is a weight: a font size always carries a unit.
        var sizeIndex = Swag.U64.Max
        for index in parts.count
        {
            let text   = parts[index].toString()
            let number = htmlParseNumber(text)
            if number.eat == text.count
            {
                continue
            }

            let parsed = .length(text, context)
            var isSize = parsed.matched and not parsed.length.isAuto() and not parsed.length.isNone()
            if not isSize and Utf8.indexOf(text, '/'_rune) != Swag.U64.Max
            {
                isSize = true
            }

            if not isSize
            {
                switch text
                {
                case "xx-small", "x-small", "small", "medium", "large",
                     "x-large", "xx-large", "smaller", "larger":
                    isSize = true
                }
            }

            if not isSize
            {
                continue
            }

            sizeIndex = index
            break
        }

        if sizeIndex == Swag.U64.Max
        {
            return
        }

        let sizeText = parts[sizeIndex].toString()
        let slash    = Utf8.indexOf(sizeText, '/'_rune)
        if phase != .Remaining
        {
            let size = slash == Swag.U64.Max ? sizeText : Latin1.trim(sizeText[0 until slash])
            .applyDeclaration(.FontSize, size, context)
        }

        if phase == .SizeOnly
        {
            return
        }

        // The shorthand resets every longhand it can set before its parts write over them.
        .italic     = false
        .fontWeight = 400
        .lineHeight = HtmlLength.auto()

        for index in sizeIndex
        {
            let text = parts[index].toString()
            switch text
            {
            case "italic", "oblique":
                .italic = true

            case "bold", "bolder":
                .fontWeight = 700

            case "lighter":
                .fontWeight = 300

            default:
                let number = htmlParseNumber(text)
                if number.eat == text.count and number.value >= 1 and number.value <= 1000
                {
                    .fontWeight = cast(u32, number.value)
                }
            }
        }

        var familyStart = sizeIndex + 1
        if slash != Swag.U64.Max
        {
            .applyDeclaration(.LineHeight, Latin1.trim(sizeText[slash + 1 to]), context)
        }
        else
        {
            if familyStart + 1 < parts.count and parts[familyStart].toString() == "/"
            {
                .applyDeclaration(.LineHeight, parts[familyStart + 1].toString(), context)
                familyStart += 2
            }
        }

        if familyStart >= parts.count
        {
            return
        }

        var family: String
        for index in familyStart until parts.count
        {
            if not family.isEmpty()
            {
                family += " "
            }

            family += parts[index]
        }

        .applyDeclaration(.FontFamily, family.toString(), context)
    }

    private mtd flexShorthand(value: string, context: *HtmlDeclarationContext)
    {
        if value == "none"
        {
            .flexGrow   = 0
            .flexShrink = 0
            .flexBasis  = HtmlLength.auto()
            return
        }

        if value == "auto"
        {
            .flexGrow   = 1
            .flexShrink = 1
            .flexBasis  = HtmlLength.auto()
            return
        }

        let parts = htmlSplitValue(value)
        if parts.isEmpty()
        {
            return
        }

        // A single number is the grow factor, and the basis collapses to zero so the factors
        // share the whole line rather than what is left of it. It is a share of the container, so it counts for nothing
        // in a column without a height.
        .flexGrow       = 1
        .flexShrink     = 1
        .flexBasis      = {}
        .flexBasis.kind = .Percent
        var numbers = 0_u32
        for part in parts
        {
            let text   = part.toString()
            let number = htmlParseNumber(text)
            if number.eat == text.count and numbers < 2
            {
                if not numbers
                {
                    .flexGrow = number.value
                }
                else
                {
                    .flexShrink = number.value
                }

                numbers += 1
                continue
            }

            let parsed = .length(text, context)
            if parsed.matched
            {
                .flexBasis = parsed.length
            }
        }
    }

    // Reads the track list of a grid container into the value pool.
    private mtd gridTrackList(value: string, context: *HtmlDeclarationContext)->struct {first: u32, count: u32}
    {
        const TrackLimit = 1024_u64
        let parts = htmlSplitValue(value)
        let first = cast(u32, context.pool.gridTracks.count)

        // `repeat()` is unrolled here so the rest of the engine only ever sees plain tracks. An
        // `auto-fill` or `auto-fit` count depends on the width layout discovers, so it keeps the
        // single flexible track the unexpanded form already produces.
        var tracks: Array!{String}
        for part in parts
        {
            if tracks.count == TrackLimit
            {
                break
            }

            let call = htmlFunctionArguments(part.toString(), "repeat")
            if call.matched and call.arguments.count == 2
            {
                let countText = Latin1.trim(call.arguments[0].toString())
                let count     = htmlParseNumber(countText)
                if count.eat == countText.count and count.value >= 1
                {
                    // A count large enough to hit this bound is hostile input, not a layout.
                    let times = cast(u32, Math.min(count.value, cast(f32, TrackLimit)))
                    let inner = htmlSplitValue(call.arguments[1].toString())
                    for _ in times
                    {
                        let remaining = TrackLimit - tracks.count
                        if not remaining
                        {
                            break
                        }

                        for track in inner[until Math.min(inner.count, remaining)]
                        {
                            tracks.add(String.from(track.toString()))
                        }
                    }

                    continue
                }
            }

            tracks.add(String.from(part.toString()))
        }

        for part in tracks
        {
            let text  = part.toString()
            let range = htmlFunctionArguments(text, "minmax")
            var track: HtmlGridTrack
            if range.matched and range.arguments.count == 2
            {
                let min = .length(range.arguments[0].toString(), context)
                let max = .length(range.arguments[1].toString(), context)
                if min.matched and min.length.kind != .Fraction
                {
                    track.minimum = min.length
                }

                track.maximum = max.matched ? max.length : HtmlLength{.Fraction, 1}
            }
            else
            {
                let size = .length(text, context)
                track.maximum = size.matched ? size.length : HtmlLength{.Fraction, 1}
                if track.maximum.kind != .Fraction
                {
                    track.minimum = track.maximum
                }
            }

            track.legacyWidth = track.maximum.resolve(context.pool, context.length)
            context.pool.gridTracks.add(track)
        }

        return {first, cast(u32, tracks.count)}
    }

    // Applies one declaration, which the cascade has already ordered and resolved.
    // Applies the CSS-wide keywords `inherit`, `unset`, and `initial` to the inherited properties
    // that documents commonly reset, and reports whether the value was one of them.
    //
    // `unset` is `inherit` for these properties. `initial` gives the engine's starting value.
    private mtd applyWideKeyword(property: HtmlProperty, value: string, context: *HtmlDeclarationContext)->bool
    {
        let initial = value == "initial"
        if not initial and value != "inherit" and value != "unset"
        {
            return false
        }

        let parent = context.parent
        let from   = initial or not parent ? HtmlComputedStyle.inherited({}) : deref parent
        switch property
        {
        case .Color:
            .color = initial ? context.defaults.text : from.color

        case .FontSize:
            .fontSize = initial or not parent ? context.defaults.fontSize : from.fontSize
            context.length.fontSize = .fontSize

        case .FontWeight:
            .fontWeight = initial ? 400 : from.fontWeight

        case .FontStyle:
            .italic = initial ? false : from.italic

        case .FontFamily:
            .fontFamily = from.fontFamily
            .fontFace   = from.fontFace
            .fontAuthor = from.fontAuthor

        case .LineHeight:
            .lineHeight = from.lineHeight

        case .LetterSpacing:
            .letterSpacing = from.letterSpacing

        case .WordSpacing:
            .wordSpacing = from.wordSpacing

        case .TabStops:
            .tabStops     = from.tabStops
            .tabStopCount = from.tabStopCount

        case .TabSize:
            .tabSize = from.tabSize

        case .TabOrigin:
            .tabOrigin = from.tabOrigin

        case .Direction:
            .rightToLeft = from.rightToLeft

        case .TextAlign:
            .textAlign = from.textAlign

        case .BackgroundRepeat:
            .backgroundRepeat = value == "inherit" ? from.backgroundRepeat : HtmlBackgroundRepeat.Both

        case .BoxShadow:
            .boxShadow = value == "inherit" ? from.boxShadow : HtmlNoNode

        case .GridArea:
            .gridArea = value == "inherit" ? from.gridArea : HtmlNoNode

        case .GridTemplateAreas:
            .gridTemplate = value == "inherit" ? from.gridTemplate : HtmlNoNode

        case .GridTemplateRows:
            .gridRowFirst = from.gridRowFirst
            .gridRowCount = value == "inherit" ? from.gridRowCount : 0

        default:
            return false
        }

        return true
    }

    mtd applyDeclaration(property: HtmlProperty, value: string, context: *HtmlDeclarationContext, fontPhase = HtmlFontShorthandPhase.All)
    {
        if .applyWideKeyword(property, value, context)
        {
            return
        }

        switch property
        {
        case .Direction:
            .setDirection(value)

        case .Display:
            .flowRoot = value == "flow-root"
            switch value
            {
            case "none":          .display = .None
            case "contents":      .display = .Contents
            case "block":         .display = .Block
            case "flow-root":     .display = .Block
            case "inline":        .display = .Inline
            case "inline-block":  .display = .InlineBlock
            case "list-item":     .display = .ListItem
            case "flex":          .display = .Flex
            case "inline-flex":   .display = .InlineFlex
            case "grid":          .display = .Grid
            case "inline-grid":   .display = .InlineGrid
            case "table":         .display = .Table
            case "table-caption": .display = .TableCaption
            case "table-row-group", "table-header-group", "table-footer-group": .display = .TableRowGroup
            case "table-row":     .display = .TableRow
            case "table-cell":    .display = .TableCell
            case "table-column", "table-column-group": .display = .TableColumnGroup
            }

        case .Position:
            switch value
            {
            case "static":   .position = .Static
            case "relative": .position = .Relative
            case "absolute": .position = .Absolute
            case "fixed":    .position = .Fixed
            case "sticky":   .position = .Sticky
            }

        case .Color:
            discard .readColor(value, ref .color)

        case .BackgroundImage:
            .setBackgroundImage(value, context)

        case .BackgroundRepeat:
            .setBackgroundRepeat(.backgroundLayerOf(value).toString())

        case .BackgroundPosition:
            .setBackgroundPosition(.backgroundLayerOf(value).toString(), context)

        case .BackgroundSize:
            .setBackgroundSize(.backgroundLayerOf(value).toString(), context)

        case .Background, .BackgroundColor:
            if property == .Background
            {
                .setBackgroundImage(value, context)
                .setBackgroundPlacement(value, context)
            }

            // Only the color of a background shorthand is honoured; an image or a gradient is
            // read as "no color of its own" so the box keeps what is behind it.
            let parts = htmlSplitValue(value)
            var parsedColor: Color
            var found:       bool
            for part in parts
            {
                if not .readColor(part.toString(), ref parsedColor)
                {
                    continue
                }

                found = true
                break
            }

            if found
            {
                .background = parsedColor
            }
            else if value == "none"
            {
                .background = Color.fromArgb(0_u32)
            }

        case .Opacity:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .opacity = Math.clamp(number.value, 0, 1)
            }

        case .Mask, .MaskImage, .WebkitMask, .WebkitMaskImage:
            .masked    = value != "none"
            .maskImage = HtmlNoNode
            let url = htmlCssUrl(value)
            if url.count
            {
                .maskImage = context.pool.addString(url)
            }

        case .ClipPath:
            .clipPath = value == "none" ? HtmlNoNode : context.pool.addString(value)

        case .Transform:
            if value.count <= HtmlTransformValueLimit
            {
                .transform = value == "none" ? HtmlNoNode : context.pool.addString(value)
            }

        case .TransformOrigin:
            if value.count <= HtmlTransformValueLimit
            {
                .transformOrigin = context.pool.addString(value)
            }

        case .Visibility:
            switch value
            {
            case "hidden", "collapse": .visible = false
            case "visible", "initial": .visible = true
            }

        case .FontSize:
            let parent      = context.parent
            let parentSize  = parent ? parent.fontSize : context.defaults.fontSize
            var sizeContext = context.length
            sizeContext.fontSize = parentSize
            sizeContext.basis    = parentSize
            sizeContext.hasBasis = true
            let parsed = htmlParseLength(context.pool, value, sizeContext)
            if parsed.matched and parsed.length.kind != .Auto
            {
                // A size of zero hides the text and the spaces of an element.
                let size = parsed.length.resolve(context.pool, sizeContext, parentSize)
                .fontSize = size >= 0 ? size : .fontSize
            }
            else
            {
                switch value
                {
                case "xx-small": .fontSize = context.defaults.fontSize * 0.5625
                case "x-small":  .fontSize = context.defaults.fontSize * 0.625
                case "small":    .fontSize = context.defaults.fontSize * 0.8125
                case "medium":   .fontSize = context.defaults.fontSize
                case "large":    .fontSize = context.defaults.fontSize * 1.125
                case "x-large":  .fontSize = context.defaults.fontSize * 1.5
                case "xx-large": .fontSize = context.defaults.fontSize * 2
                case "smaller":  .fontSize = parentSize * 0.83
                case "larger":   .fontSize = parentSize * 1.2
                }
            }

            context.length.fontSize = .fontSize

        case .FontWeight:
            switch value
            {
            case "normal":
                .fontWeight = 400

            case "bold":
                .fontWeight = 700

            case "lighter":
                .fontWeight = 300

            case "bolder":
                .fontWeight = 700

            default:
                let number = htmlParseNumber(value)
                if number.eat
                {
                    .fontWeight = cast(u32, Math.clamp(number.value, 1, 1000))
                }
            }

        case .FontStyle:
            .italic = value == "italic" or value == "oblique"

        case .FontFamily:
            let family = HtmlComputedStyle.resolveFontFamily(value, context.fonts)
            if family.matched
            {
                .fontFamily = family.kind
                .fontFace   = family.face
                .fontAuthor = family.author
            }

        case .LineHeight:
            if value == "normal"
            {
                .lineHeight = HtmlLength.auto()
            }
            else
            {
                let number = htmlParseNumber(value)
                if number.eat == (Latin1.trim(value)).count
                {
                    .lineHeight = HtmlLength.percent(number.value)
                }
                else
                {
                    let parsed = .length(value, context)
                    if parsed.matched
                    {
                        .lineHeight = parsed.length
                    }
                }
            }

        case .LetterSpacing:
            let parsed = .length(value, context)
            .letterSpacing = parsed.matched ? parsed.length.resolve(context.pool, context.length) : 0

        case .WordSpacing:
            let parsed = .length(value, context)
            .wordSpacing = parsed.matched ? parsed.length.resolve(context.pool, context.length) : 0

        case .TabStops:

            // A comma-separated ruler: each stop is a length and an optional kind (`left` by default).
            .tabStopCount = 0
            for entry in htmlSplitValue(value, ',')
            {
                let words = htmlSplitValue(entry.toString())
                if not words.count or .tabStopCount >= HtmlTabStopLimit
                {
                    continue
                }

                let position = .length(words[0].toString(), context)
                if not position.matched
                {
                    continue
                }

                var stop: HtmlTabStop
                stop.position = position.length.resolve(context.pool, context.length)
                if words.count > 1
                {
                    switch words[1].toString()
                    {
                    case "right":   stop.kind = .Right
                    case "center":  stop.kind = .Center
                    case "decimal": stop.kind = .Decimal
                    case "bar":     stop.kind = .Bar
                    }
                }

                if words.count > 2
                {
                    switch words[2].toString()
                    {
                    case "dot":        stop.leader = .Dot
                    case "hyphen":     stop.leader = .Hyphen
                    case "underscore": stop.leader = .Underscore
                    }
                }

                .tabStops[.tabStopCount] = stop
                .tabStopCount += 1
            }

        case .TabSize:
            let parsed = .length(value, context)
            .tabSize = parsed.matched ? Math.max(parsed.length.resolve(context.pool, context.length), 0) : 0

        case .TabOrigin:
            let parsed = .length(value, context)
            .tabOrigin = parsed.matched ? parsed.length.resolve(context.pool, context.length) : 0

        case .OverflowWrap:
            .overflowWrap = value == "break-word" or value == "anywhere"

        case .WordBreak:
            switch value
            {
            case "normal":     .wordBreak = .Normal
            case "break-all":  .wordBreak = .BreakAll
            case "keep-all":   .wordBreak = .KeepAll
            case "break-word": .overflowWrap = true
            }

        case .LineBreak:

            // The strictness grades govern CJK punctuation rules this engine does not model;
            // only the value that changes where a line may break is acted on.
            if value == "anywhere"
            {
                .wordBreak = .BreakAll
            }

        case .Font:
            .fontShorthand(value, context, fontPhase)

        case .TextAlign:
            switch value
            {
            case "left":    .textAlign = .Left
            case "right":   .textAlign = .Right
            case "center":  .textAlign = .Center
            case "justify": .textAlign = .Justify
            case "start":   .textAlign = .Start
            case "end":     .textAlign = .Right
            }

        case .TextTransform:
            switch value
            {
            case "none":       .textTransform = .None
            case "uppercase":  .textTransform = .Uppercase
            case "lowercase":  .textTransform = .Lowercase
            case "capitalize": .textTransform = .Capitalize
            }

        case .TextIndent:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .textIndent = parsed.length
            }

        case .TextDecoration, .TextDecorationLine:
            .textDecoration = .None
            let parts = htmlSplitValue(value)
            for part in parts
            {
                switch part.toString()
                {
                case "underline":    .textDecoration.add(.Underline)
                case "overline":     .textDecoration.add(.Overline)
                case "line-through": .textDecoration.add(.LineThrough)
                }
            }

            for part in parts
            {
                var color: Color
                if .readColor(part.toString(), ref color)
                {
                    .textDecorationColor = color
                    .hasDecorationColor  = true
                }
            }

        case .TextDecorationColor:
            var color: Color
            if .readColor(value, ref color)
            {
                .textDecorationColor = color
                .hasDecorationColor  = true
            }

        case .TextDecorationStyle:
            .textDecorationStyle = value == "dotted" ? .Dotted : .Solid

        case .TextDecorationThickness:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .textDecorationThickness = Math.max(parsed.length.resolve(context.pool, context.length), 0)
            }

        case .TextUnderlineOffset:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .textUnderlineOffset = parsed.length.resolve(context.pool, context.length)
            }

        case .TextOverflow:
            .textOverflowEllipsis = value == "ellipsis"

        case .WhiteSpace:
            switch value
            {
            case "normal":   .whiteSpace = .Normal
            case "nowrap":   .whiteSpace = .NoWrap
            case "pre":      .whiteSpace = .Pre
            case "pre-wrap", "break-spaces": .whiteSpace = .PreWrap
            case "pre-line": .whiteSpace = .PreLine
            }

        case .VerticalAlign:
            switch value
            {
            case "baseline":
                .verticalAlign = .Baseline

            case "top":
                .verticalAlign = .Top

            case "middle":
                .verticalAlign = .Middle

            case "bottom":
                .verticalAlign = .Bottom

            case "sub":
                .verticalAlign = .Sub

            case "super":
                .verticalAlign = .Super

            case "text-top":
                .verticalAlign = .TextTop

            case "text-bottom":
                .verticalAlign = .TextBottom

            default:
                let parsed = .length(value, context)
                if parsed.matched and not parsed.length.isAuto()
                {
                    .verticalAlign  = .Offset
                    .verticalOffset = parsed.length
                }
            }

        case .ListStyleType:
            switch value
            {
            case "none":                       .listStyleType = .None
            case "disc":                       .listStyleType = .Disc
            case "circle":                     .listStyleType = .Circle
            case "square":                     .listStyleType = .Square
            case "decimal":                    .listStyleType = .Decimal
            case "lower-alpha", "lower-latin": .listStyleType = .LowerAlpha
            case "upper-alpha", "upper-latin": .listStyleType = .UpperAlpha
            case "lower-roman":                .listStyleType = .LowerRoman
            case "upper-roman":                .listStyleType = .UpperRoman
            }

        case .ListStylePosition:
            .listStyleInside = value == "inside"

        case .ListStyle:
            let parts = htmlSplitValue(value)
            for part in parts
            {
                .applyDeclaration(.ListStyleType, part.toString(), context)
                .applyDeclaration(.ListStylePosition, part.toString(), context)
            }

        case .Cursor:
            .cursorPointer = value == "pointer"

        case .BoxSizing:
            .boxSizing = value == "border-box" ? .BorderBox : .ContentBox

        case .TableLayout:
            .tableFixed = value == "fixed"

        case .Float:
            .floatLeft  = value == "left"
            .floatRight = value == "right"

        case .Clear:
            .clearLeft  = value == "left" or value == "both"
            .clearRight = value == "right" or value == "both"

        case .Margin:
            .edges(value, ref .margin, context)

        case .MarginTop:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .margin.top = parsed.length
            }

        case .MarginRight:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .margin.right = parsed.length
            }

        case .MarginBottom:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .margin.bottom = parsed.length
            }

        case .MarginLeft:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .margin.left = parsed.length
            }

        case .MarginBlock:
            .logicalAxis(value, ref .margin.top, ref .margin.bottom, context)

        case .MarginBlockStart:
            .logicalEdge(value, ref .margin.top, context)

        case .MarginBlockEnd:
            .logicalEdge(value, ref .margin.bottom, context)

        case .MarginInline:
            .logicalAxis(value, .inlineStart(ref .margin), .inlineEnd(ref .margin), context)

        case .MarginInlineStart:
            .logicalEdge(value, .inlineStart(ref .margin), context)

        case .MarginInlineEnd:
            .logicalEdge(value, .inlineEnd(ref .margin), context)

        case .Padding:
            .edges(value, ref .padding, context)

        case .PaddingTop:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .padding.top = parsed.length
            }

        case .PaddingRight:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .padding.right = parsed.length
            }

        case .PaddingBottom:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .padding.bottom = parsed.length
            }

        case .PaddingLeft:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .padding.left = parsed.length
            }

        case .PaddingBlock:
            .logicalAxis(value, ref .padding.top, ref .padding.bottom, context, padding: true)

        case .PaddingBlockStart:
            .logicalEdge(value, ref .padding.top, context, padding: true)

        case .PaddingBlockEnd:
            .logicalEdge(value, ref .padding.bottom, context, padding: true)

        case .PaddingInline:
            .logicalAxis(value, .inlineStart(ref .padding), .inlineEnd(ref .padding), context, padding: true)

        case .PaddingInlineStart:
            .logicalEdge(value, .inlineStart(ref .padding), context, padding: true)

        case .PaddingInlineEnd:
            .logicalEdge(value, .inlineEnd(ref .padding), context, padding: true)

        case .Border, .BorderTop, .BorderRight, .BorderBottom, .BorderLeft, .BorderWidth,
             .BorderTopWidth, .BorderRightWidth, .BorderBottomWidth, .BorderLeftWidth,
             .BorderStyle, .BorderTopStyle, .BorderRightStyle, .BorderBottomStyle, .BorderLeftStyle,
             .BorderColor, .BorderTopColor, .BorderRightColor, .BorderBottomColor, .BorderLeftColor:
            .applyBorder(property, value, context)

        case .BoxShadow:
            .setBoxShadow(value, context)

        case .BorderRadius:
            .borderRadius(value, context)

        case .BorderTopLeftRadius:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .radiusTopLeft = parsed.length.resolve(context.pool, context.length)
            }

        case .BorderTopRightRadius:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .radiusTopRight = parsed.length.resolve(context.pool, context.length)
            }

        case .BorderBottomRightRadius:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .radiusBottomRight = parsed.length.resolve(context.pool, context.length)
            }

        case .BorderBottomLeftRadius:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .radiusBottomLeft = parsed.length.resolve(context.pool, context.length)
            }

        case .Width:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .width = parsed.length
            }

        case .Height:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .height = parsed.length
            }

        case .MinWidth:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .minWidth = parsed.length
            }

        case .MaxWidth:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .maxWidth = parsed.length
            }

        case .MinHeight:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .minHeight = parsed.length
            }

        case .MaxHeight:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .maxHeight = parsed.length
            }

        case .ScrollMarginTop:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .scrollMarginTop = parsed.length
            }

        case .Top:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .inset.top = parsed.length
            }

        case .Right:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .inset.right = parsed.length
            }

        case .Bottom:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .inset.bottom = parsed.length
            }

        case .Left:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .inset.left = parsed.length
            }

        case .Inset:
            .edges(value, ref .inset, context)

        case .ZIndex:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .zIndex = cast(s32, number.value)
            }

        case .Order:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .order = cast(s32, number.value)
            }

        case .Overflow:
            .applyDeclaration(.OverflowX, value, context)
            .applyDeclaration(.OverflowY, value, context)

        case .OverflowX:
            switch value
            {
            case "visible":        .overflowX = .Visible
            case "hidden", "clip": .overflowX = .Hidden
            case "scroll":         .overflowX = .Scroll
            case "auto":           .overflowX = .Auto
            }

        case .OverflowY:
            switch value
            {
            case "visible":        .overflowY = .Visible
            case "hidden", "clip": .overflowY = .Hidden
            case "scroll":         .overflowY = .Scroll
            case "auto":           .overflowY = .Auto
            }

        case .FlexDirection:
            switch value
            {
            case "row":            .flexDirection = .Row
            case "row-reverse":    .flexDirection = .RowReverse
            case "column":         .flexDirection = .Column
            case "column-reverse": .flexDirection = .ColumnReverse
            }

        case .FlexWrap:
            switch value
            {
            case "nowrap":       .flexWrap = .NoWrap
            case "wrap":         .flexWrap = .Wrap
            case "wrap-reverse": .flexWrap = .WrapReverse
            }

        case .FlexFlow:
            let parts = htmlSplitValue(value)
            for part in parts
            {
                .applyDeclaration(.FlexDirection, part.toString(), context)
                .applyDeclaration(.FlexWrap, part.toString(), context)
            }

        case .JustifyContent:
            let parsed = HtmlComputedStyle.justify(value)
            if parsed.matched
            {
                .justifyContent = parsed.value
            }

        case .AlignContent:
            let parsed = HtmlComputedStyle.justify(value)
            if parsed.matched
            {
                .alignContent = parsed.value
            }

        case .AlignItems:
            let parsed = HtmlComputedStyle.align(value)
            if parsed.matched
            {
                .alignItems = parsed.value
            }

        case .AlignSelf:
            let parsed = HtmlComputedStyle.align(value)
            if parsed.matched
            {
                .alignSelf    = parsed.value
                .hasAlignSelf = value != "auto"
            }

        case .Flex:
            .flexShorthand(value, context)

        case .FlexGrow:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .flexGrow = number.value
            }

        case .FlexShrink:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .flexShrink = number.value
            }

        case .FlexBasis:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .flexBasis = parsed.length
            }

        case .Gap, .GridGap:
            let parts = htmlSplitValue(value)
            if parts.count
            {
                let row = .length(parts[0].toString(), context)
                if row.matched
                {
                    .rowGap    = row.length
                    .columnGap = row.length
                }

                if parts.count > 1
                {
                    let column = .length(parts[1].toString(), context)
                    if column.matched
                    {
                        .columnGap = column.length
                    }
                }
            }

        case .RowGap, .GridRowGap:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .rowGap = parsed.length
            }

        case .ColumnGap, .GridColumnGap:
            let parsed = .length(value, context)
            if parsed.matched
            {
                .columnGap = parsed.length
            }

        case .GridTemplateColumns:
            if Utf8.compare(value, "none", .Latin1NoCase) == 0
            {
                .gridColumnCount = 0
            }
            else
            {
                let tracks = .gridTrackList(value, context)
                .gridColumnFirst = tracks.first
                .gridColumnCount = tracks.count
            }

        case .GridTemplateRows:
            if Utf8.compare(value, "none", .Latin1NoCase) == 0
            {
                .gridRowCount = 0
            }
            else
            {
                let tracks = .gridTrackList(value, context)
                .gridRowFirst = tracks.first
                .gridRowCount = tracks.count
            }

        case .GridTemplateAreas:
            if Utf8.compare(value, "none", .Latin1NoCase) == 0
            {
                .gridTemplate = HtmlNoNode
            }
            else
            {
                let template = htmlGridTemplateAreas(value, context.pool)
                if template.rows
                {
                    .gridTemplate = cast(u32, context.pool.gridTemplates.count)
                    context.pool.gridTemplates.add(template)
                }
            }

        case .GridArea:
            if Utf8.compare(value, "auto", .Latin1NoCase) == 0
            {
                .gridArea = HtmlNoNode
            }
            else if htmlGridAreaIdentifier(value)
            {
                .gridArea = context.pool.addString(value)
            }

        case .GridColumn, .GridColumnStart:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .gridColumn = cast(s32, number.value)
            }

        case .GridRow, .GridRowStart:
            let number = htmlParseNumber(value)
            if number.eat
            {
                .gridRow = cast(s32, number.value)
            }

        case .Content:
            let text = Latin1.trim(value)
            if text.count and (text[0] == '"' or text[0] == '\'')
            {
                let decoded = htmlDecodeCssText(text)
                if decoded.valid
                {
                    .content    = context.pool.addString(decoded.text.toString())
                    .hasContent = true
                }
            }
            else if text == "open-quote" or text == "close-quote"
            {
                .content    = context.pool.addString(text == "open-quote" ? "\u201C" : "\u201D")
                .hasContent = true
            }
            else if text == "none" or text == "normal"
            {
                .hasContent = false
            }
            else
            {
                // A counter, an attribute reference, or an image generates a box with no text of
                // its own, which is exactly what a decorative rule wants.
                .content    = context.pool.addString("")
                .hasContent = true
            }

        case .Unknown, .Custom:
            break
        }
    }
}
