#global #[Swag.StrictSafety]
#global internal

using Core, Pixel

// What a laid-out box is.
//
// An inline element never becomes a box: it becomes a run of items inside the block that
// contains it, which is what lets one paragraph mixing several spans stay one line-broken
// object instead of a tree of nested fragments.
enum HtmlBoxKind
{
    Block
    Flex
    Grid
    Table
    TableRow
    TableCell
    Replaced
}

// What one entry of an inline formatting context carries.
enum HtmlInlineKind: u8
{
    Text
    Space
    Tab
    Break
    Atomic
    OpenInline
    CloseInline
    OutOfLine     // A float or a positioned box met in the middle of a line, which is a child of the block.
}

// One entry of an inline formatting context, before and after line breaking.
//
// A long document holds millions of them, one for each word and each space, so its members are as
// narrow as their values allow. Text offsets fit 32 bits because a document is at most 48 MB.
struct HtmlInlineItem
{
    kind:        HtmlInlineKind
    leader:      HtmlTabLeader     // What fills a tab, up to its stop.
    style:       u32
    node:        u32 = HtmlNoNode
    box:         u32 = HtmlNoNode
    textStart:   u32
    textCount:   u32
    sourceStart: u32
    sourceEnd:   u32
    width:       f32
    margin:      f32     // What the width of an element's edge leaves outside its border.
    ascent:      f32
    descent:     f32
    x:           f32
    y:           f32
    raise:       f32     // How far above the baseline of the line the inline elements around it lift its own baseline.
    visible:     bool

    // The element around the item, if any, that hangs from the top of the line or stands on its bottom. All that it
    // holds moves with it.
    aligned:  u32 = HtmlNoNode
    atBottom: bool

    // A soft hyphen (`&shy;`) followed this run in the source: a line may break here, and the
    // hyphen is drawn only where a break was taken.
    softHyphen:    bool
    hyphenAtBreak: bool

    // A `<wbr>` followed this item in the source: a line may break after it.
    breakAfter: bool

    // The transform that produced the drawn text changed the length of a letter, so an offset in it
    // is not an offset in the source.
    remapped: bool

    // The tail of a run the line breaker split mid-word. A later, wider layout merges it back
    // into its head first, so every layout starts from the same items.
    continuation: bool
}

impl HtmlInlineItem
{
    // Reports whether each byte of the drawn text stands for one byte of its source range.
    mtd const mapsSource()->bool => not .remapped and .textCount != 0 and .sourceEnd - .sourceStart == .textCount
}

// What one line shows of an inline element that has a background, a border or a shadow.
struct HtmlInlineFragment
{
    rect:   Math.Rectangle     // Its border box, without the sides that other lines have.
    node:   u32
    style:  u32
    item:   u32      // The item it is painted before.
    opens:  bool     // The element starts on this line.
    closes: bool     // The element ends on this line.
}

// An inline element that has something to paint around its content and that the line being placed has not ended.
struct HtmlOpenInline
{
    node:     u32
    style:    u32
    raise:    f32
    aligned:  u32 = HtmlNoNode
    fragment: u32     // Its fragment on the current line.
}

// What hangs from the top of a line or stands on its bottom, as one piece.
struct HtmlAlignedGroup
{
    key:      u32
    atBottom: bool
    ascent:   f32
    descent:  f32
    baseline: f32
}

// One laid-out line of an inline formatting context.
struct HtmlLineBox
{
    top:      f32
    height:   f32
    baseline: f32
    left:     f32
    width:    f32
    first:    u32
    last:     u32
}

// What a box draws in the margin reserved beside its content.
enum HtmlMarkerKind
{
    None
    Text
    DisclosureClosed
    DisclosureOpen
    Checked
}

// One box of the layout tree.
//
// Rectangles are border boxes in document coordinates, so painting and hit testing never have to
// walk back up the tree to find out where a box really is.
struct HtmlBox
{
    node   = HtmlNoNode
    style:     u32
    kind:      HtmlBoxKind
    parent = HtmlNoNode
    children:  Array!{u32}
    items:     Array!{HtmlInlineItem}
    lines:     Array!{HtmlLineBox}
    fragments: Array!{HtmlInlineFragment}     // In the order of their items.

    // Whether any child carries a non-zero positioned stacking level. Almost no box does, and
    // the flag is what lets painting and hit testing walk the children once instead of scanning
    // them per stacking level.
    hasStacked: bool

    rect:    Math.Rectangle
    content: Math.Rectangle

    // Paint-only CSS transform in document coordinates. Layout stays in its untransformed frame.
    paintTransform = Math.Transform2.Identity

    // Complete subtree extent used to prune painting without losing visible overflow.
    paintBounds: Math.Rectangle

    // Paint effects can extend beyond the scroll and hit-test extent of the box tree.
    inkBounds: Math.Rectangle

    // Viewport-fixed boxes keep their existing paint order. Their ancestors cannot use only
    // the bounds of the scrolling contents to discard the branch.
    viewportFixed:      bool
    hasFixedDescendant: bool

    // A list item draws its own marker, which sits outside the content box.
    marker:      String
    markerKind:  HtmlMarkerKind
    markerWidth: f32

    // An independently scrolled region keeps the size its content really needs, and the offset
    // the reader has moved it to.
    scrollHeight: f32
    scrollTop:    f32
    scrollable:   bool

    // A sticky box is placed in normal flow and then held against the viewport edge while its
    // container is still on screen.
    sticky:    bool
    stickyTop: f32

    // The height comes from the style and not from the content, so the margins at the end of the content stay inside.
    endsApart: bool

    // The box went below a float that its `clear` names, which keeps its margins from collapsing with those before it.
    clears: bool

    // How far from its place in the flow a relative box is drawn: what follows it ignores this.
    relative: Math.Point

    // A line of the block, or of the anonymous block beside it, has the place of this float or positioned box.
    onLine: bool

    // Where the flow would have put an out-of-flow box had it stayed in it. An automatic inset
    // resolves there, which is what `top: auto` on a positioned box means. A container that has
    // no flow position to offer, such as a flex or grid row, gives its content origin instead.
    staticPos: Math.Point

    // The border height this box took at `measuredWidth` with the height its own style gives it, and what its content
    // took of it. A flex container asks for it before it knows the height to give to the box.
    measuredWidth:   f32
    measuredBasis:   HtmlContainingBlock
    measuredHeight:  f32
    measuredContent: f32
    hasMeasured:     bool

    // The height that a percentage height of an image is a share of, or -1 when it is not known.
    heightBasis: f32 = -1

    // Whether this box is already waiting in the out-of-flow queue. A container laid out more
    // than once — a table sizing its columns — must not enqueue the same box twice.
    outOfFlowQueued: bool

    // Intrinsic sizes are measured once, because a table column and a shrink-to-fit box both
    // need them and both are laid out more than once.
    minContent:   f32
    maxContent:   f32
    hasIntrinsic: bool
}

impl HtmlBox
{
    mtd const isTableStructure()->bool => .kind == .Table or .kind == .TableRow or .kind == .TableCell

    // Reports whether the box lays its children out as lines of text rather than as blocks.
    mtd const hasInlineContent()->bool => not .items.isEmpty()
}
