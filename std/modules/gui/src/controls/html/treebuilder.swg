#global #[Swag.StrictSafety]
#global internal

using Core

// What a start or an end tag may do depends on where the tree stands, as the HTML standard describes it.
//
// Frames have no place here: a frame set is a page like another, whose `noframes` content is what it shows.
enum HtmlInsertion
{
    BeforeHead
    InHead
    AfterHead
    InBody
    InTable
    InCaption
    InColumnGroup
    InTableBody
    InRow
    InCell
}

// What the construction of the tree asks about an element.
#[Swag.EnumFlags]
enum HtmlTagTraits: u16
{
    None = 0
    Special        // Neither an end tag nor the end of a list item looks past it.
    Scope          // An end tag inside it closes nothing outside it.
    Section        // Its start ends an open paragraph.
    Closes         // Its end tag closes everything inside it.
    Implied        // Its end tag can be left out.
    Formatting     // It opens again after the block that cut it.
    Heading
    HeadPart      // It stays in the head of a document that has no body yet.
    TablePart     // It stands inside a table only.
}

// An element whose formatting still applies. One without an element separates those of a cell or a caption from the
// ones outside it.
struct HtmlActiveFormat
{
    element = HtmlNoNode
    tag: HtmlTag
}

// A start tag on its way into the tree.
struct HtmlStartTag
{
    #[Swag.View]
    name: string     // Folded to lower case.
    #[Swag.View]
    source:     string
    scan:       HtmlTagScan
    tag:        HtmlTag
    fromSource: bool     // Whether `name` is a part of the source.
    offset:     u64
}

// Where a new node goes: before a sibling when there is one, or else at the end of a parent.
struct HtmlTreePlace
{
    parent: u32
    before = HtmlNoNode
}

// The most elements that a document opens again after the blocks that cut them. A page of tags that never end would
// otherwise hold hundreds of nodes for each of its tags.
const HtmlMaxReopened = 0x4_0000_u32

// Returns what the construction of the tree knows about a tag.
func htmlTagTraits(tag: HtmlTag)->HtmlTagTraits
{
    switch tag
    {
    case .Address, .Article, .Aside, .Blockquote, .Center, .Details, .Dir,
         .Div, .Dl, .FieldSet, .FigCaption, .Figure, .Footer, .Header, .HGroup,
         .Listing, .Main, .Menu, .Nav, .Ol, .Pre, .Section, .Summary, .Ul:
        return .Special | .Section | .Closes

    case .Dialog, .Search:                             return .Section | .Closes
    case .H1, .H2, .H3, .H4, .H5, .H6:                 return .Special | .Section | .Heading
    case .P:                                           return .Special | .Section | .Implied
    case .Li, .Dd, .Dt:                                return .Special | .Implied
    case .Form, .PlainText, .Xmp:                      return .Special | .Section
    case .Button:                                      return .Special | .Closes
    case .Select:                                      return .Special | .Scope | .Closes
    case .Applet, .Marquee, .Object:                   return .Special | .Scope
    case .Table, .Html:                                return .Special | .Scope
    case .Template:                                    return .Special | .Scope | .HeadPart
    case .Caption, .Td, .Th:                           return .Special | .Scope | .TablePart
    case .Col, .ColGroup, .TBody, .TFoot, .THead, .Tr: return .Special | .TablePart
    case .Base, .Link, .Meta, .Script, .Style, .Title: return .Special | .HeadPart
    case .OptGroup, .Option, .Rb, .Rp, .Rt, .Rtc:      return .Implied
    case .A, .B, .Big, .Code, .Em, .Font, .I, .NoBr, .S, .Small, .Strike, .Strong, .Tt, .U: return .Formatting

    case .Area, .Body, .Br, .Embed, .Frame, .FrameSet, .Head, .Hr, .IFrame, .Img, .Input,
         .NoEmbed, .NoFrames, .NoScript, .Param, .Source, .TextArea, .Track, .Wbr:
        return .Special

    default: return .None
    }
}

// Builds the tree from the tags and the text that the parser reads, putting right what the source left open, closed
// twice or misplaced in the way the HTML standard describes, which is that of every browser.
impl HtmlParser
{
    // Reports whether an element stands on lines of its own, so that it interrupts a paragraph.
    func startsBlock(tag: HtmlTag)->bool
    {
        switch tag
        {
        case .Li, .Dt, .Dd, .Hr, .Table: return true
        default: return htmlTagTraits(tag) & .Section != .None
        }
    }

    // Returns the element that new content goes into.
    mtd const current()->u32 => .stack.back().element

    // Reports whether an open element is the one that a tag names.
    mtd const isNamed(open: HtmlOpenElement, tag: HtmlTag, name: string)->bool => open.tag == tag and (tag != .Unknown or .document.name(open.element) == name)

    // Reports whether an element with that tag is open.
    mtd const isOpen(tag: HtmlTag)->bool
    {
        for open in .stack where open.tag == tag
        {
            return true
        }

        return false
    }

    // Returns the stack position of the innermost open element with that tag, or zero when an element that stops the
    // search stands before it. `Button`, `Ol` and `Table` name the wider and narrower scopes of the standard.
    private mtd const inScope(tag: HtmlTag, within = HtmlTag.Unknown)->u64
    {
        for back in reversed(.stack.count) where back
        {
            let open = .stack[back]
            if open.tag == tag and not open.foreign
            {
                return back
            }

            if open.foreign
            {
                if within != .Table and .takesHtml(back)
                {
                    return 0
                }

                continue
            }

            if within == .Table
            {
                if open.tag == .Table or open.tag == .Template or open.tag == .Html
                {
                    return 0
                }

                continue
            }

            if htmlTagTraits(open.tag) & .Scope or
               within == .Button and
               open.tag == .Button or
               within == .Ol and
               (open.tag == .Ol or open.tag == .Ul)
            {
                return 0
            }
        }

        return 0
    }

    // Closes the elements above a stack position, and the one that stands there.
    private mtd closeAt(position: u64)
        where ends .stack
    {
        .stack.resize(position)
    }

    // Closes the elements whose end tag can be left out, but not one with the excepted tag.
    private mtd closeImplied(except = HtmlTag.Unknown)
        where ends .stack
    {
        while .stack.count > 1
        {
            let tag = .stack.back().tag
            if tag == except or not (htmlTagTraits(tag) & .Implied)
            {
                return
            }

            .stack.removeBack()
        }
    }

    // Closes the open paragraph, if any.
    private mtd closeParagraph()
        where ends .stack
    {
        let position = .inScope(.P, .Button)
        if position
        {
            .closeAt(position)
        }
    }

    // Closes everything down to the innermost element that one of three tags names, or to the root of what is parsed.
    private mtd closeTo(first, second, third: HtmlTag)
        where ends .stack
    {
        while .stack.count > 1
        {
            let tag = .stack.back().tag
            if tag == first or tag == second or tag == third or tag == .Template or tag == .Html
            {
                return
            }

            .stack.removeBack()
        }
    }

    // Forgets the formatting that a cell, a caption or an object held.
    private mtd clearFormats()
    {
        while .formats.count
        {
            let last = .formats.back()
            .formats.removeBack()
            if last.element == HtmlNoNode
            {
                return
            }
        }
    }

    // Finds what the open elements say of the insertion point after some of them closed.
    private mtd resetInsertion()
    {
        for back in reversed(.stack.count) where back
        {
            switch .stack[back].tag
            {
            case .Td, .Th:
                .insertion = .InCell
                return

            case .Tr:
                .insertion = .InRow
                return

            case .TBody, .THead, .TFoot:
                .insertion = .InTableBody
                return

            case .Caption:
                .insertion = .InCaption
                return

            case .ColGroup:
                .insertion = .InColumnGroup
                return

            case .Table:
                .insertion = .InTable
                return

            case .Head:
                .insertion = .InHead
                return

            case .Template, .Body:
                .insertion = .InBody
                return

            default:
                break
            }
        }

        .insertion = .mode == .Fragment or .bodyElement != HtmlNoNode ? .InBody : .AfterHead
    }

    // Returns where content goes that belongs in `target`.
    //
    // What the structure of a table does not accept goes in front of the table.
    private mtd const placeIn(target: HtmlOpenElement)->HtmlTreePlace
    {
        if not .fostering
        {
            return {target.element}
        }

        switch target.tag
        {
        case .Table, .TBody, .THead, .TFoot, .Tr: break
        default: return {target.element}
        }

        for back in reversed(.stack.count) where back
        {
            let open = .stack[back]
            if open.tag == .Template
            {
                return {open.element}
            }

            if open.tag == .Table
            {
                let parent = .document.constNode(open.element).parent
                return parent == HtmlNoNode ? HtmlTreePlace{.stack[back - 1].element} : HtmlTreePlace{parent, open.element}
            }
        }

        return {target.element}
    }

    // Adds and opens an element that nothing in the source spells.
    #[Swag.Discardable]
    private mtd openImplied(tag: HtmlTag, offset: u64)->u32
        where ends .stack
        where ends any HtmlDocument.nodes
    {
        var implied: HtmlRange
        let element = .document.addElement(.current(), implied, tag, offset)
        .stack.add({element, tag, false})
        return element
    }

    // Adds an element that an end tag without a start stands for.
    private mtd addEmpty(tag: HtmlTag, offset: u64)
        where ends any HtmlDocument.nodes
    {
        var implied: HtmlRange
        let place = .placeIn(.stack.back())
        if place.before == HtmlNoNode
        {
            discard .document.addElement(place.parent, implied, tag, offset)
        }
        else
        {
            discard .document.insertElementBefore(place.before, implied, tag, offset)
        }
    }

    // Opens a part of a table that nothing in the source spells, and reports whether the depth bound allows it.
    private mtd openImpliedPart(tag: HtmlTag, offset: u64, insertion: HtmlInsertion)->bool
        where ends .stack
        where ends any HtmlDocument.nodes
    {
        if .stack.count >= HtmlMaxElementDepth
        {
            .depthCapped = true
            return false
        }

        .openImplied(tag, offset)
        .insertion = insertion
        return true
    }

    // Opens an element that changes what may follow it. One that the depth bound keeps closed changes nothing.
    private mtd openPart(start: *const HtmlStartTag, insertion: HtmlInsertion, holdsFormats = false)
    {
        let depth = .stack.count
        .open(start)
        if .stack.count == depth
        {
            return
        }

        .insertion = insertion
        if holdsFormats
        {
            .formats.add({})
        }
    }

    // Adds the element of a start tag to the tree, without opening it.
    #[Swag.Discardable]
    private mtd addLeaf(start: *const HtmlStartTag)->u32
        where ends any HtmlDocument.nodes
        where ends any HtmlDocument.attributePool
        where ends any HtmlDocument.classPool
    {
        // Only a tag this engine does not know has to remember how it was spelled, and it can do that by addressing
        // the source unless the name had to be folded.
        var spelling: HtmlRange
        if start.tag == .Unknown
        {
            spelling = start.fromSource ? HtmlDocument.sourceRange(.sourceStart(start.name), start.name.count) : .document.intern(start.name)
        }

        let place   = .placeIn(.stack.back())
        let element = place.before == HtmlNoNode ?
                      .document.addElement(place.parent, spelling, start.tag, start.offset) :
                      .document.insertElementBefore(place.before, spelling, start.tag, start.offset)
        .flushAttributes(element, start.source)
        return element
    }

    // Adds the element of a start tag to the tree and opens it.
    //
    // Past the depth bound the element stays in the tree as a leaf and its content lands in the deepest kept ancestor,
    // so a hostile nesting flattens instead of overflowing the recursive passes downstream.
    #[Swag.Discardable]
    private mtd open(start: *const HtmlStartTag, foreign = false)->u32
        where ends .stack
        where ends any HtmlDocument.nodes
        where ends any HtmlDocument.attributePool
        where ends any HtmlDocument.classPool
    {
        let element = .addLeaf(start)
        if .stack.count >= HtmlMaxElementDepth
        {
            .depthCapped = true
        }
        else
        {
            .stack.add({element, start.tag, foreign})
        }

        return element
    }

    // Opens an element whose content holds no markup.
    private mtd openRaw(start: *const HtmlStartTag)
    {
        .stack.add({.addLeaf(start), start.tag, false})
        .inRawText = true
        .rawTag    = start.tag
    }

    // Reports whether two elements give the same formatting.
    private mtd const isSameFormat(first, second: u32)->bool
    {
        let left  = .document.attributes(first)
        let right = .document.attributes(second)
        if left.count != right.count
        {
            return false
        }

        for attribute in left
        {
            var found = false
            for other in right where .document.text(other.name) == .document.text(attribute.name)
            {
                found = .document.text(other.value) == .document.text(attribute.value)
                break
            }

            if not found
            {
                return false
            }
        }

        return true
    }

    // Opens a formatting element, which opens again after the blocks that cut it. Three of the same are enough.
    private mtd openFormat(start: *const HtmlStartTag)
    {
        let depth   = .stack.count
        let element = .open(start)
        if .stack.count == depth
        {
            return
        }

        var same  = 0_u32
        var first = 0_u64
        for back in reversed(.formats.count)
        {
            let format = .formats[back]
            if format.element == HtmlNoNode
            {
                break
            }

            if format.tag == start.tag and .isSameFormat(format.element, element)
            {
                same  += 1
                first = back
            }
        }

        if same >= 3
        {
            .formats.removeAtOrdered(first)
        }

        .formats.add({element, start.tag})
    }

    // Adds an open copy of a formatting element, with the attributes of the first.
    private mtd copyOf(element: u32, place: HtmlTreePlace)->u32
        where ends any HtmlDocument.nodes
    {
        let source     = .document.constNode(element)
        let tag        = source.tag
        let offset     = source.sourceOffset
        let attributes = source.attributes
        let classes    = source.classes
        var implied: HtmlRange
        let result     = place.before == HtmlNoNode ?
                         .document.addElement(place.parent, implied, tag, offset) :
                         .document.insertElementBefore(place.before, implied, tag, offset)
        let copy = .document.node(result)
        copy.attributes = attributes
        copy.classes    = classes
        .reopened       += 1
        return result
    }

    // Opens again the formatting elements that a block closed while they still applied.
    private mtd reopenFormats()
        where ends .stack
        where ends any HtmlDocument.nodes
    {
        var first = .formats.count
        while first
        {
            let format = .formats[first - 1]
            if format.element == HtmlNoNode or .positionOf(format.element)
            {
                break
            }

            first -= 1
        }

        for index in first until .formats.count
        {
            if .stack.count >= HtmlMaxElementDepth or .reopened >= HtmlMaxReopened
            {
                return
            }

            let format = .formats[index]
            let copy   = .copyOf(format.element, .placeIn(.stack.back()))
            .stack.add({copy, format.tag, false})
            .formats[index].element = copy
        }
    }

    // Returns the stack position of an open element, or zero when it is closed.
    private mtd const positionOf(element: u32)->u64
    {
        for back in reversed(.stack.count) where back and .stack[back].element == element
        {
            return back
        }

        return 0
    }

    // Returns one more than the position of an element among the formats, or zero.
    private mtd const formatOf(element: u32)->u64
    {
        for back in reversed(.formats.count) where .formats[back].element == element
        {
            return back + 1
        }

        return 0
    }

    // Closes a formatting element, whose formatting stays on the part of a block that it still covers.
    //
    // This is the adoption agency of the standard, whose steps and limits decide what every browser shows of
    // `<b>one<p>two</b>three</p>`.
    private mtd closeFormat(tag: HtmlTag)
    {
        const MaxRounds = 8_u32
        const MaxCopies = 3_u32

        if .stack.back().tag == tag and not .formatOf(.current())
        {
            .stack.removeBack()
            return
        }

        for _ in MaxRounds
        {
            var formatAt = .formats.count
            while formatAt and
                  .formats[formatAt - 1].element != HtmlNoNode and
                  .formats[formatAt - 1].tag != tag
            {
                formatAt -= 1
            }

            if not formatAt or .formats[formatAt - 1].element == HtmlNoNode
            {
                .closeOrdinary(tag, HtmlDocument.tagName(tag))
                return
            }

            formatAt -= 1
            let format   = .formats[formatAt].element
            let position = .positionOf(format)
            if not position
            {
                .formats.removeAtOrdered(formatAt)
                return
            }

            for index in position + 1 until .stack.count where htmlTagTraits(.stack[index].tag) & .Scope or .takesHtml(index)
            {
                return
            }

            var blockAt = position + 1
            while blockAt < .stack.count and not (htmlTagTraits(.stack[blockAt].tag) & .Special)
            {
                blockAt += 1
            }

            if blockAt == .stack.count
            {
                .closeAt(position)
                .formats.removeAtOrdered(formatAt)
                return
            }

            // The elements between the two are copied around the block, or dropped when they do not format.
            let block    = .stack[blockAt]
            let ancestor = .stack[position - 1]
            var bookmark = formatAt
            var last     = block.element
            var copies   = 0_u32
            for at in reversed(blockAt) where at > position
            {
                let between = .stack[at]
                var entry   = .formatOf(between.element)
                copies += 1
                if entry and copies > MaxCopies
                {
                    .formats.removeAtOrdered(entry - 1)
                    bookmark -= entry - 1 < bookmark ? 1 : 0
                    entry    = 0
                }

                if not entry
                {
                    .stack.removeAtOrdered(at)
                    continue
                }

                let copy = .copyOf(between.element, {ancestor.element})
                .formats[entry - 1].element = copy
                .stack[at].element = copy
                if last == block.element
                {
                    bookmark = entry
                }

                .document.moveNode(last, copy)
                last = copy
            }

            let place = .placeIn(ancestor)
            .document.moveNode(last, place.parent, place.before)

            // What the block holds takes the formatting that the element had around it.
            let copy = .copyOf(format, {block.element})
            .document.moveChildren(block.element, copy)

            let old = .formatOf(format) - 1
            .formats.removeAtOrdered(old)
            bookmark -= old < bookmark ? 1 : 0
            .formats.insertAt(bookmark, {copy, tag})
            .stack.removeAtOrdered(position)
            .stack.insertAt(.positionOf(block.element) + 1, {copy, tag, false})
        }
    }

    // Closes the innermost element with that name, unless a block that the tag does not name is open inside it.
    private mtd closeOrdinary(tag: HtmlTag, name: string)
        where ends .stack
    {
        for back in reversed(.stack.count) where back
        {
            let open = .stack[back]
            if not open.foreign and .isNamed(open, tag, name)
            {
                .closeAt(back)
                return
            }

            if htmlTagTraits(open.tag) & .Special or .takesHtml(back)
            {
                return
            }
        }
    }

    // Reports whether an open element of a drawing or a formula holds HTML again.
    private mtd const takesHtml(position: u64)->bool
    {
        let open = .stack[position]
        if not open.foreign
        {
            return false
        }

        if open.tag == .Title
        {
            return true
        }

        switch .document.name(open.element)
        {
        case "foreignobject", "desc", "mi", "mo", "mn", "ms", "mtext", "annotation-xml": return true
        default: return false
        }
    }

    // Reports whether new content belongs to a drawing or a formula.
    mtd const inForeign()->bool => .stack.back().foreign and not .takesHtml(.stack.count - 1)

    // Closes the drawing or the formula that content of a page stands in.
    private mtd leaveForeign()
    {
        while .inForeign()
        {
            .stack.removeBack()
        }
    }

    // Takes a start tag that stands in a drawing or a formula, and reports whether it stays there. An element of a page
    // that has no meaning in it ends it.
    private mtd openForeign(start: *const HtmlStartTag)->bool
    {
        switch start.tag
        {
        case .B, .Big, .Blockquote, .Body, .Br, .Center, .Code, .Dd, .Div, .Dl,
             .Dt, .Em, .Embed, .H1, .H2, .H3, .H4, .H5, .H6, .Head, .Hr, .I, .Img,
             .Li, .Listing, .Menu, .Meta, .NoBr, .Ol, .P, .Pre, .Ruby, .S, .Small,
             .Span, .Strong, .Strike, .Sub, .Sup, .Table, .Tt, .U, .Ul, .Var:
            .leaveForeign()
            return false

        case .Font:
            for attribute in .pending
            {
                let name = start.source[attribute.name.start until attribute.name.start + attribute.name.count]
                if Utf8.compare(name, "color", .Latin1NoCase) == 0 or
                   Utf8.compare(name, "face", .Latin1NoCase) == 0 or
                   Utf8.compare(name, "size", .Latin1NoCase) == 0
                {
                    .leaveForeign()
                    return false
                }
            }

            .addForeign(start)
            return true

        default:
            .addForeign(start)
            return true
        }
    }

    // Adds an element of a drawing or a formula, which closes itself when its tag says so.
    private mtd addForeign(start: *const HtmlStartTag)
    {
        if not start.scan.selfClosing
        {
            .open(start, true)
            return
        }

        let element = .addLeaf(start)
        if start.tag == .Svg
        {
            .document.recordInlineSvg(element, start.scan.end + 1)
        }
    }

    // Takes an end tag that stands in a drawing or a formula, and reports whether it closed something there.
    private mtd closeForeign(tag: HtmlTag, name: string, end: u64)->bool
    {
        if tag == .P or tag == .Br
        {
            .leaveForeign()
            return false
        }

        for back in reversed(.stack.count) where back
        {
            let open = .stack[back]
            if not open.foreign
            {
                return false
            }

            if .isNamed(open, tag, name)
            {
                if tag == .Svg
                {
                    .document.recordInlineSvg(open.element, end)
                }

                .closeAt(back)
                return true
            }
        }

        return false
    }

    // Reads the attributes of a second `html` or `body` tag into the element that the document already has, whose own
    // stay as they are.
    private mtd mergeAttributes(element: u32, source: string)
        where ends .pending
        where ends any HtmlDocument.attributePool
        where ends any HtmlDocument.classPool
    {
        const MaxMerges = 64_u32
        if element == HtmlNoNode
        {
            return
        }

        for back in reversed(.pending.count)
        {
            let name = .pending[back].name
            if .document.hasAttribute(element, String.toLower(source[name.start until name.start + name.count]).toString())
            {
                .pending.removeAtOrdered(back)
            }
        }

        if .pending.count and .merges < MaxMerges
        {
            .merges += 1
            .document.extendAttributes(element)
            .flushAttributes(element, source)
        }
    }

    // Makes sure that the document has its `html` element.
    private mtd ensureHtml(offset: u64)
    {
        if .htmlElement == HtmlNoNode
        {
            .htmlElement = .openImplied(.Html, offset)
        }
    }

    // Goes from the start of a document to its body for content that belongs there.
    mtd enterBody(offset: u64)
        where ends any HtmlDocument.nodes
        where ends .stack
    {
        .ensureHtml(offset)
        if .insertion == .BeforeHead
        {
            .headElement = .openImplied(.Head, offset)
            .insertion   = .InHead
        }

        if .insertion == .InHead
        {
            .closeAt(2)
            .insertion = .AfterHead
        }

        if .insertion == .AfterHead
        {
            .bodyElement = .openImplied(.Body, offset)
            .insertion   = .InBody
        }
    }

    // Takes a start tag that stands before the body of a document, and reports whether it stays there.
    private mtd openBeforeBody(start: *const HtmlStartTag)->bool
    {
        if start.tag == .Html
        {
            .ensureHtml(start.offset)
            .mergeAttributes(.htmlElement, start.source)
            return true
        }

        if start.tag == .Head
        {
            if .insertion == .BeforeHead
            {
                .ensureHtml(start.offset)
                .headElement = .open(start)
                .insertion   = .InHead
            }

            return true
        }

        if start.tag == .Body
        {
            if .insertion != .AfterHead
            {
                .enterHead(start.offset)
                .closeAt(2)
            }

            .bodyElement = .open(start)
            .insertion   = .InBody
            return true
        }

        if .stack.back().tag == .NoScript and
           start.tag != .Link and
           start.tag != .Meta and
           start.tag != .Style
        {
            if start.tag == .NoScript
            {
                return true
            }

            .stack.removeBack()
        }

        // The content of `noscript` is that of the page, because nothing here runs a script.
        if start.tag != .NoScript and not (htmlTagTraits(start.tag) & .HeadPart) or start.tag == .NoScript and .insertion == .AfterHead
        {
            .enterBody(start.offset)
            return false
        }

        let after = .insertion == .AfterHead
        .enterHead(start.offset)
        if after
        {
            .stack.add({.headElement, HtmlTag.Head, false})
        }

        if start.tag == .NoScript
        {
            .open(start)
        }
        else
        {
            .openHeadPart(start)
        }

        if after
        {
            .stack.removeAtOrdered(2)
            .insertion = .insertion == .InHead ? .AfterHead : .insertion
        }

        return true
    }

    // Opens the head of a document that has none.
    private mtd enterHead(offset: u64)
    {
        .ensureHtml(offset)
        if .insertion == .BeforeHead
        {
            .headElement = .openImplied(.Head, offset)
            .insertion   = .InHead
        }
    }

    // Adds an element that a head can hold.
    private mtd openHeadPart(start: *const HtmlStartTag)
    {
        switch start.tag
        {
        case .Script, .Style, .Title: .openRaw(start)
        case .Template: .openPart(start, .InBody, true)
        default:        .addLeaf(start)
        }
    }

    // Takes a start tag that the structure of a table stands around, and reports whether it is done with.
    private mtd openInTable(start: *const HtmlStartTag)->bool
    {
        for
        {
            let part = htmlTagTraits(start.tag) & .TablePart
            switch .insertion
            {
            case .InCell:
                if not part
                {
                    return false
                }

                if not .closeCell()
                {
                    return true
                }

            case .InCaption:
                if not part
                {
                    return false
                }

                if not .closeCaption()
                {
                    return true
                }

            case .InColumnGroup:
                if start.tag == .Col
                {
                    .addLeaf(start)
                    return true
                }

                if start.tag == .Template
                {
                    .openHeadPart(start)
                    return true
                }

                if .stack.back().tag != .ColGroup
                {
                    return true
                }

                .stack.removeBack()
                .insertion = .InTable

            case .InRow:
                if start.tag == .Td or start.tag == .Th
                {
                    .closeTo(.Tr, .Tr, .Tr)
                    .openPart(start, .InCell, true)
                    return true
                }

                if not part
                {
                    return .openInTableItself(start)
                }

                if not .closeRow()
                {
                    return true
                }

            case .InTableBody:
                if start.tag == .Tr
                {
                    .closeTo(.TBody, .THead, .TFoot)
                    .openPart(start, .InRow)
                    return true
                }

                if start.tag == .Td or start.tag == .Th
                {
                    .closeTo(.TBody, .THead, .TFoot)
                    if not .openImpliedPart(.Tr, start.offset, .InRow)
                    {
                        return true
                    }

                    continue
                }

                if not part
                {
                    return .openInTableItself(start)
                }

                if not .closeRows()
                {
                    return true
                }

            case .InTable:
                if not part
                {
                    return .openInTableItself(start)
                }

                .closeTo(.Table, .Table, .Table)
                switch start.tag
                {
                case .Caption:
                    .openPart(start, .InCaption, true)
                    return true

                case .ColGroup:
                    .openPart(start, .InColumnGroup)
                    return true

                case .Col:
                    if not .openImpliedPart(.ColGroup, start.offset, .InColumnGroup)
                    {
                        return true
                    }

                case .TBody, .THead, .TFoot:
                    .openPart(start, .InTableBody)
                    return true

                default:
                    if not .openImpliedPart(.TBody, start.offset, .InTableBody)
                    {
                        return true
                    }
                }

            default:
                return false
            }
        }
    }

    // Takes a start tag that stands between the parts of a table without being one, and reports whether it is done with.
    private mtd openInTableItself(start: *const HtmlStartTag)->bool
    {
        switch start.tag
        {
        case .Table:
            let position = .inScope(.Table, .Table)
            if not position
            {
                return true
            }

            .closeAt(position)
            .resetInsertion()
            .openTag(start)
            return true

        case .Style, .Script, .Template:
            .openHeadPart(start)
            return true

        case .Input:
            for attribute in .pending
            {
                let name  = start.source[attribute.name.start until attribute.name.start + attribute.name.count]
                let value = start.source[attribute.value.start until attribute.value.start + attribute.value.count]
                if Utf8.compare(name, "type", .Latin1NoCase) == 0 and Utf8.compare(value, "hidden", .Latin1NoCase) == 0
                {
                    .addLeaf(start)
                    return true
                }
            }

        case .Form:
            if .formElement == HtmlNoNode and not .isOpen(.Template)
            {
                .formElement = .addLeaf(start)
            }

            return true

        default:
            break
        }

        .fostering = true
        .openInBody(start)
        .fostering = false
        return true
    }

    // Closes the open cell, and reports whether there was one.
    private mtd closeCell()->bool
    {
        let position = Math.max(.inScope(.Td, .Table), .inScope(.Th, .Table))
        if not position
        {
            return false
        }

        .closeAt(position)
        .clearFormats()
        .insertion = .InRow
        return true
    }

    // Closes the open caption, and reports whether there was one.
    private mtd closeCaption()->bool
    {
        let position = .inScope(.Caption, .Table)
        if not position
        {
            return false
        }

        .closeAt(position)
        .clearFormats()
        .insertion = .InTable
        return true
    }

    // Closes the open row, and reports whether there was one.
    private mtd closeRow()->bool
    {
        let position = .inScope(.Tr, .Table)
        if not position
        {
            return false
        }

        .closeAt(position)
        .insertion = .InTableBody
        return true
    }

    // Closes the open group of rows, and reports whether there was one.
    private mtd closeRows()->bool
    {
        let position = Math.max(.inScope(.TBody, .Table), .inScope(.THead, .Table), .inScope(.TFoot, .Table))
        if not position
        {
            return false
        }

        .closeAt(position)
        .insertion = .InTable
        return true
    }

    // Takes a start tag to its place in the tree.
    mtd openTag(start: *const HtmlStartTag)
        where ends .pending
        where ends any HtmlDocument.nodes
        where ends any HtmlDocument.classPool
        where ends any HtmlDocument.attributePool
        where ends .formats
        where ends .stack
    {
        if .inForeign() and .openForeign(start)
        {
            return
        }

        // Frames are not shown, so what a page holds for a reader without them is.
        if start.tag == .FrameSet or start.tag == .Frame
        {
            return
        }

        if .insertion < .InBody and .openBeforeBody(start)
        {
            return
        }

        if .insertion > .InBody and .openInTable(start)
        {
            return
        }

        .openInBody(start)
    }

    // Takes a start tag that stands in the body, a cell or a caption.
    private mtd openInBody(start: *const HtmlStartTag)
    {
        let traits = htmlTagTraits(start.tag)
        if traits & .TablePart
        {
            return
        }

        if traits & .Section
        {
            if start.tag == .Form and .formElement != HtmlNoNode and not .isOpen(.Template)
            {
                return
            }

            .closeParagraph()
            if traits & .Heading and htmlTagTraits(.stack.back().tag) & .Heading
            {
                .stack.removeBack()
            }
        }

        if traits & .Formatting
        {
            if start.tag == .A
            {
                .closeLink()
            }

            .reopenFormats()
            if start.tag == .NoBr and .inScope(.NoBr)
            {
                .closeFormat(.NoBr)
                .reopenFormats()
            }

            .openFormat(start)
            return
        }

        switch start.tag
        {
        case .Html:
            .mergeAttributes(.htmlElement, start.source)

        case .Body:
            .mergeAttributes(.bodyElement, start.source)

        case .Head:
            break

        case .Base, .Link, .Meta, .Script, .Style, .Template, .Title:
            .openHeadPart(start)

        case .Pre, .Listing:
            .open(start)
            .dropNewline = true

        case .Form:
            let element = .open(start)
            if not .isOpen(.Template)
            {
                .formElement = element
            }

        case .Li, .Dd, .Dt:
            .closeItem(start.tag)
            .closeParagraph()
            .open(start)

        case .PlainText, .IFrame, .NoEmbed:
            .openRaw(start)

        case .TextArea:
            .openRaw(start)
            .dropNewline = true

        case .Xmp:
            .reopenFormats()
            .openRaw(start)

        case .Button:
            let position = .inScope(.Button)
            if position
            {
                .closeAt(position)
            }

            .reopenFormats()
            .open(start)

        case .Applet, .Marquee, .Object:
            .reopenFormats()
            .openPart(start, .insertion, true)

        case .Table:

            // A paragraph of an old page holds the table that starts in it.
            if not .document.quirks
            {
                .closeParagraph()
            }

            .openPart(start, .InTable)

        case .Param, .Source, .Track:
            .addLeaf(start)

        case .Hr:
            .closeParagraph()
            if .inScope(.Select)
            {
                .closeImplied()
            }

            .addLeaf(start)

        case .Input:
            let position = .inScope(.Select)
            if position
            {
                .closeAt(position)
            }

            .reopenFormats()
            .addLeaf(start)

        case .Area, .Br, .Embed, .Img, .Wbr:
            .reopenFormats()
            .addLeaf(start)

        case .Select:
            let position = .inScope(.Select)
            if position
            {
                .closeAt(position)
                return
            }

            .reopenFormats()
            .open(start)

        case .Option, .OptGroup:
            if .inScope(.Select)
            {
                .closeImplied(start.tag == .Option ? .OptGroup : .Unknown)
            }
            else if .stack.back().tag == .Option
            {
                .stack.removeBack()
            }

            .reopenFormats()
            .open(start)

        case .Rb, .Rtc, .Rp, .Rt:
            if .inScope(.Ruby)
            {
                .closeImplied(start.tag == .Rp or start.tag == .Rt ? .Rtc : .Unknown)
            }

            .open(start)

        case .Svg, .Math:
            .reopenFormats()
            .addForeign(start)

        default:
            if not (traits & .Section)
            {
                .reopenFormats()
            }

            .open(start)
        }
    }

    // Closes the list item that a new one follows.
    private mtd closeItem(tag: HtmlTag)
    {
        for back in reversed(.stack.count) where back
        {
            let open = .stack[back].tag
            if open == tag or tag != .Li and (open == .Dd or open == .Dt)
            {
                .closeAt(back)
                return
            }

            if htmlTagTraits(open) & .Special and open != .Address and open != .Div and open != .P
            {
                return
            }
        }
    }

    // Closes the link that a new one follows, since a link holds no other.
    private mtd closeLink()
    {
        for back in reversed(.formats.count)
        {
            let format = .formats[back]
            if format.element == HtmlNoNode
            {
                return
            }

            if format.tag == .A
            {
                .closeFormat(.A)
                let left = .formatOf(format.element)
                if left
                {
                    .formats.removeAtOrdered(left - 1)
                }

                let position = .positionOf(format.element)
                if position
                {
                    .stack.removeAtOrdered(position)
                }

                return
            }
        }
    }

    // Takes an end tag, whose name is folded, to what it closes. `end` is the source position just after it.
    mtd closeTag(tag: HtmlTag, name: string, offset, end: u64)
        where ends any HtmlDocument.nodes
        where ends .formats
        where ends .stack
    {
        if .stack.back().foreign and .closeForeign(tag, name, end)
        {
            return
        }

        if .insertion < .InBody
        {
            if tag == .Head and .insertion == .BeforeHead
            {
                .enterHead(offset)
            }

            if tag == .Head or tag == .NoScript or tag == .Template
            {
                let position = .inScope(tag)
                if position
                {
                    .closeAt(position)
                    .insertion = tag == .Head ? .AfterHead : .insertion
                }

                return
            }

            if tag != .Body and tag != .Html and tag != .Br
            {
                return
            }

            .enterBody(offset)
        }

        if .insertion > .InBody and .closeInTable(tag, name, offset)
        {
            return
        }

        .closeInBody(tag, name, offset)
    }

    // Takes an end tag that the structure of a table stands around, and reports whether it is done with.
    private mtd closeInTable(tag: HtmlTag, name: string, offset: u64)->bool
        where ends any HtmlDocument.nodes
        where ends .formats
        where ends .stack
    {
        let part = tag == .Table or tag == .Body or tag == .Html or htmlTagTraits(tag) & .TablePart
        if not part and .insertion != .InColumnGroup or tag == .Template
        {
            if .insertion != .InCell and .insertion != .InCaption and tag != .Template
            {
                .fostering = true
                .closeInBody(tag, name, offset)
                .fostering = false
                return true
            }

            return false
        }

        if tag == .Body or tag == .Html or tag == .Col
        {
            return true
        }

        for
        {
            switch .insertion
            {
            case .InCell:
                if tag == .Td or tag == .Th
                {
                    let position = .inScope(tag, .Table)
                    if position
                    {
                        .closeAt(position)
                        .clearFormats()
                        .insertion = .InRow
                    }

                    return true
                }

                if tag == .Caption or tag == .ColGroup or not .inScope(tag, .Table) or not .closeCell()
                {
                    return true
                }

            case .InCaption:
                if tag != .Caption and tag != .Table or not .closeCaption() or tag == .Caption
                {
                    return true
                }

            case .InColumnGroup:
                if .stack.back().tag != .ColGroup
                {
                    return true
                }

                .stack.removeBack()
                .insertion = .InTable
                if tag == .ColGroup
                {
                    return true
                }

                if not part
                {
                    return .closeInTable(tag, name, offset)
                }

            case .InRow:
                if tag == .Caption or
                   tag == .ColGroup or
                   tag == .Td or
                   tag == .Th or
                   not .inScope(tag, .Table)
                {
                    return true
                }

                if not .closeRow() or tag == .Tr
                {
                    return true
                }

            case .InTableBody:
                switch tag
                {
                case .TBody, .THead, .TFoot:
                    let position = .inScope(tag, .Table)
                    if position
                    {
                        .closeAt(position)
                        .insertion = .InTable
                    }

                    return true

                case .Table:
                    if not .closeRows()
                    {
                        return true
                    }

                default:
                    return true
                }

            case .InTable:
                let position = tag == .Table ? .inScope(.Table, .Table) : 0
                if position
                {
                    .closeAt(position)
                    .resetInsertion()
                }

                return true

            default:
                return false
            }
        }
    }

    // Takes an end tag that stands in the body, a cell or a caption.
    private mtd closeInBody(tag: HtmlTag, name: string, offset: u64)
    {
        let traits = htmlTagTraits(tag)
        if traits & .Formatting
        {
            .closeFormat(tag)
            return
        }

        if traits & .Closes
        {
            let position = .inScope(tag)
            if position
            {
                .closeAt(position)
            }

            return
        }

        if traits & .Heading
        {
            for back in reversed(.stack.count) where back
            {
                let open = htmlTagTraits(.stack[back].tag)
                if open & .Heading
                {
                    .closeAt(back)
                    return
                }

                if open & .Scope or .takesHtml(back)
                {
                    return
                }
            }

            return
        }

        switch tag
        {
        case .Body, .Html:

            // What follows the end of a page still belongs to it.
            break

        case .Template:
            for back in reversed(.stack.count) where back and .stack[back].tag == .Template
            {
                .closeAt(back)
                .clearFormats()
                .resetInsertion()
                break
            }

        case .Form:
            let form = .formElement
            if .isOpen(.Template)
            {
                let position = .inScope(.Form)
                if position
                {
                    .closeAt(position)
                }

                return
            }

            .formElement = HtmlNoNode
            let position = .inScope(.Form)
            if form != HtmlNoNode and position and .stack[position].element == form
            {
                .closeImplied()
                let still = .positionOf(form)
                if still
                {
                    .stack.removeAtOrdered(still)
                }
            }

        case .P:
            if not .inScope(.P, .Button)
            {
                .addEmpty(.P, offset)
            }

            .closeParagraph()

        case .Li, .Dd, .Dt:
            let position = .inScope(tag, tag == .Li ? .Ol : .Unknown)
            if position
            {
                .closeAt(position)
            }

        case .Applet, .Marquee, .Object:
            let position = .inScope(tag)
            if position
            {
                .closeAt(position)
                .clearFormats()
            }

        case .Br:
            .reopenFormats()
            .addEmpty(.Br, offset)

        default:
            .closeOrdinary(tag, name)
        }
    }

    // Appends decoded text at the insertion point.
    //
    // Text arriving in several pieces joins the node the previous piece produced, so a document read in chunks yields
    // exactly the tree the whole source yields.
    mtd emitText(text: string, hasReference: bool, offset: u64)
        where ends .stack
        where ends any HtmlDocument.nodes
    {
        var skip = text.count ? .eatDroppedNewline(text) : 0
        if .insertion < .InBody or
           .insertion == .InColumnGroup or
           .document.constNode(0).firstChild == HtmlNoNode
        {
            // White space between the sections of a document is not content; anything else is what starts the body.
            while skip < text.count and isHtmlSpace(text[skip])
            {
                skip += 1
            }
        }

        let content = text[skip to]
        if not content.count
        {
            return
        }

        if .insertion < .InBody
        {
            .enterBody(offset + skip)
        }

        if .insertion == .InColumnGroup and .stack.back().tag == .ColGroup
        {
            .stack.removeBack()
            .insertion = .InTable
        }

        if .inForeign()
        {
            .document.appendText(.current(), .internText(content, hasReference), offset + skip)
            return
        }

        // Only genuine content goes in front of a table. The white space between its rows stays where the source put
        // it, unless it goes on with the run of the previous chunk.
        var spacing = false
        switch .stack.back().tag
        {
        case .Table, .TBody, .THead, .TFoot, .Tr:
            .fostering    = true
            spacing       = isBlank(content) and not .fosteredText
            .fostering    = not spacing
            .fosteredText = not spacing

        default:
            break
        }

        if not spacing
        {
            .reopenFormats()
        }

        let decoded = .internText(content, hasReference)
        let place   = .placeIn(.stack.back())
        .fostering = false
        if place.before == HtmlNoNode
        {
            .document.appendText(place.parent, decoded, offset + skip)
        }
        else
        {
            .document.insertTextBefore(place.before, decoded, offset + skip)
        }
    }

    // Reports whether text holds nothing but white space.
    private func isBlank(text: string)->bool
    {
        for byte in text where not isHtmlSpace(byte)
        {
            return false
        }

        return true
    }
}
