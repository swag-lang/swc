#global internal

using Core

// How a compound selector relates to the one written before it.
enum HtmlCombinator
{
    Descendant
    Child
    NextSibling
    LaterSibling
}

// The comparison an attribute selector performs.
enum HtmlAttributeMatch
{
    Exists
    Equals
    Includes
    DashMatch
    Prefix
    Suffix
    Contains
}

// The generated box a selector addresses, when it addresses one.
enum HtmlPseudoElement
{
    None
    Before
    After
    Marker
    Unsupported
}

// The state-dependent and structural conditions a compound selector carries.
#[Swag.EnumFlags]
enum HtmlPseudoClass
{
    None = 0
    Root
    FirstChild
    LastChild
    OnlyChild
    FirstOfType
    LastOfType
    Empty
    Target
    Checked
    Disabled
    Nth
    NthOfType
    Hover
    Never
}

// One `[name op "value"]` condition.
struct HtmlAttributeSelector
{
    name:  String
    value: String
    match: HtmlAttributeMatch
}

// One compound selector: everything written between two combinators.
//
// `:not(...)`, `:is(...)` and `:where(...)` hold compound selectors of their own, which live in
// the sheet's shared pool so this stays a flat value.
struct HtmlSelectorPart
{
    tag:           String
    id:            String
    classes:       Array!{String}
    attributes:    Array!{HtmlAttributeSelector}
    pseudo = HtmlPseudoClass.None
    pseudoElement: HtmlPseudoElement

    // The `an+b` form of a structural pseudo-class, matching positions `a*k + b` for `k >= 0`.
    nthA:        s32
    nthB:        s32
    rejectFirst: u32
    rejectCount: u32
    acceptFirst: u32
    acceptCount: u32
    combinator:  HtmlCombinator
}

// One declaration, kept as text until an element needs its computed value.
//
// A declaration is parsed once and matched many times, so its value only becomes a length or a
// color for the elements that actually select it.
struct HtmlDeclaration
{
    property:  HtmlProperty
    name:      String
    value:     String
    important: bool
}

impl HtmlDeclaration
{
    // Reports whether the declaration can name a picture by its `url()`.
    mtd const namesResource()->bool
    {
        switch .property
        {
        case .Background, .BackgroundImage, .Mask, .MaskImage, .WebkitMask, .WebkitMaskImage: return true
        default: return false
        }
    }
}

// The declarations one `{ ... }` block holds, shared by every selector of its group.
struct HtmlDeclarationBlock
{
    declarations: Array!{HtmlDeclaration}
}

// One selector with the block it applies.
struct HtmlRule
{
    parts:       Array!{HtmlSelectorPart}
    block:       u32
    media = HtmlNoNode
    specificity: u32
    order:       u32
    hover:       bool
}

// What the surroundings answer when a media query asks.
struct HtmlMediaState
{
    viewportWidth:   f32
    viewportHeight:  f32
    darkScheme:      bool
    initialFontSize: f32 = 16
}

// A query can be nested under another @media rule or a stylesheet's media attribute.
struct HtmlMediaCondition
{
    query:  String
    parent: u32
}

// A parsed collection of CSS rules, indexed for matching.
//
// Rules are bucketed by the id, classes and tag of their subject, so an element only compares
// itself against the rules that can possibly apply to it. A sheet with a thousand rules then
// costs a handful of comparisons per element instead of a thousand.
struct HtmlStyleSheet
{
    blocks:             Array!{HtmlDeclarationBlock}
    rules:              Array!{HtmlRule}
    subParts:           Array!{HtmlSelectorPart}
    media:              Array!{HtmlMediaCondition}
    idIndex:            HashTable!{String, Array!{u32}}
    classIndex:         HashTable!{String, Array!{u32}}
    tagIndex:           HashTable!{String, Array!{u32}}
    universal:          Array!{u32}
    fonts:              HtmlFontFaces
    order:              u32
    hasHoverVisibility: bool
    hasTargetSelectors: bool

    // Lifetime count used to verify that cached source sheets are not parsed again.
    parseCount: u64
}

// The document state a selector can ask about.
struct HtmlMatchContext
{
    #[Swag.View]
    late document: *HtmlDocument

    targetNode = HtmlNoNode
    mediaOn:     Array!{bool}
    hoverNode  = HtmlNoNode
    assumeHover: bool

    elementIndex:    Array!{u32}
    elementCount:    Array!{u32}
    typeIndex:       Array!{u32}
    typeCount:       Array!{u32}
    previousElement: Array!{u32}
    numElements:     u64
}

impl HtmlMatchContext
{
    mtd const isHovered(element: u32)->bool
    {
        if .assumeHover
        {
            return true
        }

        var node = .hoverNode
        while node != HtmlNoNode
        {
            if node == element
            {
                return true
            }

            node = .document.constNode(node).parent
        }

        return false
    }

    // Records sibling relationships once so structural pseudo-classes do not repeatedly scan a
    // large parent's children. Stored previous-element indices are offset by one, leaving zero as
    // the sentinel for nodes without a previous element.
    mtd prepare(document: *HtmlDocument)
        where .document keeps document
        where ends .elementCount
        where ends .elementIndex
        where ends .previousElement
        where ends .typeCount
        where ends .typeIndex
    {
        .document = document
        .elementIndex.clear()
        .elementCount.clear()
        .typeIndex.clear()
        .typeCount.clear()
        .previousElement.clear()
        .numElements = 0
        .elementIndex.resize(document.nodes.count)
        .elementCount.resize(document.nodes.count)
        .typeIndex.resize(document.nodes.count)
        .typeCount.resize(document.nodes.count)
        .previousElement.resize(document.nodes.count)

        var totals:  HashTable!{String, u32}
        var indices: HashTable!{String, u32}
        for parentIndex in document.nodes.count
        {
            let children = document.children(cast(u32, parentIndex))
            if children.first == HtmlNoNode
            {
                continue
            }

            totals.clear()
            var count    = 0_u32
            var previous = HtmlNoNode
            for child in children
            {
                let node = document.constNode(child)
                if node.kind != .Element
                {
                    continue
                }

                count                   += 1
                .numElements            += 1
                .elementIndex[child]    = count
                .previousElement[child] = previous == HtmlNoNode ? 0 : previous + 1
                previous                = child
                totals.findOrAdd(document.name(child)).value += 1
            }

            indices.clear()
            for child in children
            {
                let node = document.constNode(child)
                if node.kind != .Element
                {
                    continue
                }

                .elementCount[child] = count
                let name  = document.name(child)
                let index = indices.findOrAdd(name)
                index.value       += 1
                .typeIndex[child] = index.value
                .typeCount[child] = totals.tryFind(name)!.value
            }
        }
    }

    mtd const elementPosition(element: u32)->struct { index: u32, count: u32 }
    {
        if element >= (.elementIndex).count or not .elementIndex[element]
        {
            return {index: 1, count: 1}
        }

        return {index: .elementIndex[element], count: .elementCount[element]}
    }

    mtd const typePosition(element: u32)->struct { index: u32, count: u32 }
    {
        if element >= (.typeIndex).count or not .typeIndex[element]
        {
            return {index: 1, count: 1}
        }

        return {index: .typeIndex[element], count: .typeCount[element]}
    }

    mtd const previous(element: u32)->u32
    {
        if element >= (.previousElement).count or not .previousElement[element]
        {
            return HtmlNoNode
        }

        return .previousElement[element] - 1
    }
}

impl HtmlSelectorPart
{
    // Adds the weight this compound selector contributes, in the usual three CSS categories.
    mtd const addSpecificity(specificity: *u32)
    {
        if not .id.isEmpty()
        {
            deref specificity += 1 << 20
        }

        deref specificity += cast(u32, .classes.count) << 10
        deref specificity += cast(u32, .attributes.count) << 10
        if .pseudo != .None
        {
            deref specificity += 1 << 10
        }

        if not .tag.isEmpty()
        {
            deref specificity += 1
        }

        if .pseudoElement != .None
        {
            deref specificity += 1
        }
    }
}

impl HtmlStyleSheet
{
    mtd clear()
    {
        .blocks.clear()
        .rules.clear()
        .subParts.clear()
        .media.clear()
        .idIndex.clear()
        .classIndex.clear()
        .tagIndex.clear()
        .universal.clear()
        .fonts              = {}
        .order              = 0
        .hasHoverVisibility = false
        .hasTargetSelectors = false
    }

    // Registers a rule under the most selective key its subject offers.
    private mtd indexRule(index: u32)
    {
        let subject = .rules[index].parts.backPtr()
        if not subject.id.isEmpty()
        {
            .idIndex.findOrAdd(subject.id).value.add(index)
            return
        }

        if subject.classes.count
        {
            .classIndex.findOrAdd(subject.classes[0]).value.add(index)
            return
        }

        if not subject.tag.isEmpty()
        {
            .tagIndex.findOrAdd(subject.tag).value.add(index)
            return
        }

        .universal.add(index)
    }

    // Collects every rule that can apply to an element, in source order.
    mtd const candidates(document: *const HtmlDocument, element: u32, output: *Array!{u32})
        where ends output
    {
        output.clear()
        let id = document.id(element)
        if id.count
        {
            let found = .idIndex.tryFind(id)
            if found
            {
                output.add(found.value.toSlice())
            }
        }

        for value in document.classes(element)
        {
            let found = .classIndex.tryFind(document.text(deref value))
            if found
            {
                output.add(found.value.toSlice())
            }
        }

        let byTag = .tagIndex.tryFind(document.name(element))
        if byTag
        {
            output.add(byTag.value.toSlice())
        }

        output.add(.universal.toSlice())
        output.sort()
    }

    // Reports whether one compound selector describes an element.
    mtd const matchesPart(part: *const HtmlSelectorPart, element: u32, context: *const HtmlMatchContext)->bool
    {
        let document = context.document
        let node     = document.constNode(element)
        if node.kind != .Element
        {
            return false
        }

        if not part.tag.isEmpty() and part.tag != document.name(element)
        {
            return false
        }

        if not part.id.isEmpty() and part.id != document.id(element)
        {
            return false
        }

        for value in part.classes where not document.hasClass(element, value.toString())
        {
            return false
        }

        for attribute in part.attributes where not .matchesAttribute(attribute, element, document)
        {
            return false
        }

        if part.pseudo != .None and not .matchesPseudo(part, element, context)
        {
            return false
        }

        for index in part.rejectCount where .matchesPart(ref .subParts[part.rejectFirst + index], element, context)
        {
            return false
        }

        if part.acceptCount
        {
            var accepted: bool
            for index in part.acceptCount where .matchesPart(ref .subParts[part.acceptFirst + index], element, context)
            {
                accepted = true
                break
            }

            if not accepted
            {
                return false
            }
        }

        return true
    }

    private mtd const matchesAttribute(attribute: *const HtmlAttributeSelector, element: u32, document: *const HtmlDocument)->bool
    {
        if not document.hasAttribute(element, attribute.name.toString())
        {
            return false
        }

        let value    = document.attribute(element, attribute.name.toString())
        let expected = attribute.value.toString()
        switch attribute.match
        {
        case .Exists:
            return true

        case .Equals:
            return value == expected

        case .Includes:
            for part in Tokenize.split(value, ' '_u8) where part == expected
            {
                return true
            }

            return false

        case .DashMatch:
            return value == expected or
                   (Utf8.startsWith(value, expected) and
                    value.count > expected.count and
                    value[expected.count] == '-')

        case .Prefix:
            return expected.count and Utf8.startsWith(value, expected)

        case .Suffix:
            return expected.count and Utf8.endsWith(value, expected)

        case .Contains:
            return expected.count and Utf8.contains(value, expected)
        }
    }

    private mtd const matchesPseudo(part: *const HtmlSelectorPart, element: u32, context: *const HtmlMatchContext)->bool
    {
        let document = context.document
        let pseudo   = part.pseudo
        if pseudo.has(.Never)
        {
            return false
        }

        if pseudo.has(.Hover) and not context.isHovered(element)
        {
            return false
        }

        if pseudo.has(.Root) and document.constNode(element).parent != 0
        {
            return false
        }

        if pseudo.has(.Target) and element != context.targetNode
        {
            return false
        }

        if pseudo.has(.Checked) and not document.hasAttribute(element, "checked")
        {
            return false
        }

        if pseudo.has(.Disabled) and not document.hasAttribute(element, "disabled")
        {
            return false
        }

        if pseudo.has(.Empty) and document.constNode(element).firstChild != HtmlNoNode
        {
            return false
        }

        let structural = HtmlPseudoClass.FirstChild |
                         .LastChild |
                         .OnlyChild |
                         .FirstOfType |
                         .LastOfType |
                         .Nth |
                         .NthOfType
        if (pseudo & structural) == .None
        {
            return true
        }

        let position = context.elementPosition(element)
        if pseudo.has(.FirstChild) and position.index != 1
        {
            return false
        }

        if pseudo.has(.LastChild) and position.index != position.count
        {
            return false
        }

        if pseudo.has(.OnlyChild) and position.count != 1
        {
            return false
        }

        if pseudo.has(.Nth) and not HtmlStyleSheet.matchesNthForm(part.nthA, part.nthB, position.index)
        {
            return false
        }

        if pseudo.has(.FirstOfType) or pseudo.has(.LastOfType) or pseudo.has(.NthOfType)
        {
            let ofType = context.typePosition(element)
            if pseudo.has(.FirstOfType) and ofType.index != 1
            {
                return false
            }

            if pseudo.has(.LastOfType) and ofType.index != ofType.count
            {
                return false
            }

            if pseudo.has(.NthOfType) and not HtmlStyleSheet.matchesNthForm(part.nthA, part.nthB, ofType.index)
            {
                return false
            }
        }

        return true
    }

    // Reports whether a position satisfies an `a*k + b` form for some non-negative integer `k`.
    private func matchesNthForm(a, b: s32, index: u32)->bool
    {
        let position = cast(s32, index)
        if a == 0
        {
            return position == b
        }

        let delta = position - b
        if a > 0
        {
            return delta >= 0 and delta % a == 0
        }

        return delta <= 0 and delta % a == 0
    }

    // Reports whether a whole selector chain describes an element.
    //
    // The chain is matched from its subject backwards, because that is the direction in which a
    // failing compound selector rejects the rule immediately.
    mtd const matches(rule: *const HtmlRule, element: u32, context: *const HtmlMatchContext)->bool
    {
        if rule.media != HtmlNoNode and (rule.media >= context.mediaOn.count or not context.mediaOn[rule.media])
        {
            return false
        }

        if not .matchesPart(ref rule.parts[rule.parts.count - 1], element, context)
        {
            return false
        }

        if rule.parts.count == 1
        {
            return true
        }

        return .matchesAncestors(rule, cast(u32, rule.parts.count) - 1, element, context)
    }

    private mtd const matchesAncestors(rule: *const HtmlRule, partIndex: u32, element: u32, context: *const HtmlMatchContext)->bool
    {
        if not partIndex
        {
            return true
        }

        let document = context.document
        let part     = ref rule.parts[partIndex]
        let previous = ref rule.parts[partIndex - 1]
        switch part.combinator
        {
        case .Child:
            let parent = document.constNode(element).parent
            if parent == HtmlNoNode or not .matchesPart(previous, parent, context)
            {
                return false
            }

            return .matchesAncestors(rule, partIndex - 1, parent, context)

        case .Descendant:
            var walk = document.constNode(element).parent
            while walk != HtmlNoNode
            {
                if .matchesPart(previous, walk, context) and .matchesAncestors(rule, partIndex - 1, walk, context)
                {
                    return true
                }

                walk = document.constNode(walk).parent
            }

            return false

        case .NextSibling:
            let sibling = context.previous(element)
            if sibling == HtmlNoNode or not .matchesPart(previous, sibling, context)
            {
                return false
            }

            return .matchesAncestors(rule, partIndex - 1, sibling, context)

        case .LaterSibling:
            var sibling = context.previous(element)
            while sibling != HtmlNoNode
            {
                if .matchesPart(previous, sibling, context) and .matchesAncestors(rule, partIndex - 1, sibling, context)
                {
                    return true
                }

                sibling = context.previous(sibling)
            }

            return false
        }
    }

    // Answers the queries in insertion order, with each enclosing query before its children.
    mtd const evaluateMedia(state: HtmlMediaState)->Array!{bool}
    {
        var result: #returntype
        for condition in .media
        {
            let parentMatches = condition.parent == HtmlNoNode or result[condition.parent]
            result.add(parentMatches and HtmlStyleSheet.evaluateMediaQuery(condition.query.toString(), state))
        }

        return result
    }

    private func evaluateMediaQuery(query: string, state: HtmlMediaState)->bool
    {
        for alternative in Tokenize.split(query, ','_u8) where HtmlStyleSheet.evaluateMediaAlternative(Latin1.trim(alternative), state)
        {
            return true
        }

        return false
    }

    private func evaluateMediaAlternative(query: string, state: HtmlMediaState)->bool
    {
        var negated: bool
        var text = Latin1.trim(query)
        if Utf8.startsWith(text, "not ")
        {
            negated = true
            text    = Latin1.trim(text[4 to])
        }
        else if Utf8.startsWith(text, "only ")
        {
            text = Latin1.trim(text[5 to])
        }

        var matched = true
        var index   = 0_u64
        while index < text.count
        {
            while index < text.count and isHtmlSpace(text[index])
            {
                index += 1
            }

            if index >= text.count
            {
                break
            }

            if text[index] == '('
            {
                var scan  = index
                let inner = htmlReadBalanced(text, ref scan)
                if not HtmlStyleSheet.evaluateMediaFeature(inner, state)
                {
                    matched = false
                }

                index = scan
                continue
            }

            var wordEnd = index
            while wordEnd < text.count and not isHtmlSpace(text[wordEnd]) and text[wordEnd] != '('
            {
                wordEnd += 1
            }

            // The only media types a document window can answer for are the screen ones.
            let word = String.from(text[index until wordEnd]).toLower()
            if word == "print" or word == "speech"
            {
                matched = false
            }

            index = wordEnd
        }

        return negated ? not matched : matched
    }

    private func evaluateMediaFeature(feature: string, state: HtmlMediaState)->bool
    {
        let colon = Utf8.indexOf(feature, ':'_rune)
        let name  = String.from(Latin1.trim(colon == Swag.U64.Max ? feature : feature[0 until colon])).toLower()
        let value = String.from(Latin1.trim(colon == Swag.U64.Max ? "" : feature[colon + 1 to])).toLower()

        var context: HtmlLengthContext

        // Media queries use the initial font size, independent of the declarations they select.
        context.fontSize       = state.initialFontSize
        context.rootFontSize   = state.initialFontSize
        context.viewportWidth  = state.viewportWidth
        context.viewportHeight = state.viewportHeight

        var pool: HtmlValuePool
        let length = htmlParseLength(ref pool, value.toString(), context)
        let pixels = length.matched ? length.length.resolve(ref pool, context) : 0

        switch name.toString()
        {
        case "prefers-color-scheme":   return value == (state.darkScheme ? "dark" : "light")
        case "min-width":              return state.viewportWidth >= pixels
        case "max-width":              return state.viewportWidth <= pixels
        case "min-height":             return state.viewportHeight >= pixels
        case "max-height":             return state.viewportHeight <= pixels
        case "width":                  return state.viewportWidth == pixels
        case "height":                 return state.viewportHeight == pixels
        case "orientation":            return value == (state.viewportWidth >= state.viewportHeight ? "landscape" : "portrait")
        case "prefers-reduced-motion": return value == "no-preference" or not value.length
        case "prefers-contrast":       return value == "no-preference" or not value.length
        }

        // A feature the engine does not model describes the host rather than the document, and a
        // desktop browser answers most of them positively.
        return true
    }
}

// Removes comments from a stylesheet, leaving the text a rule parser can scan linearly.
private func htmlStripCssComments(source: string)->String
{
    var result: #returntype
    var index  = 0_u64
    var copied = 0_u64

    while index < source.count
    {
        let character = source[index]
        if character == '"' or character == '\''
        {
            index = htmlScanCssString(source, index).next
            continue
        }

        if character == '/' and index + 1 < source.count and source[index + 1] == '*'
        {
            result += source[copied until index]
            let end = Utf8.indexOf(source, "*/", index + 2)
            index  = end == Swag.U64.Max ? source.count : end + 2
            copied = index
            continue
        }

        index += 1
    }

    if not copied
    {
        return String.from(source)
    }

    result += source[copied to]
    return result
}

impl HtmlStyleSheet
{
    // Appends a stylesheet's rules under its optional media condition.
    mtd parse(source: string, mediaQuery: string = "", origin: HtmlStyleSource = {})
        where ends .media
    {
        .parseSource(source, mediaQuery, HtmlNoNode, origin)
    }

    // Reads a linked or imported sheet in place, before following rules enter the cascade.
    mtd appendStyleResource(location, query: string, origin: HtmlStyleSource, parent = HtmlNoNode)
        where ends .media
        where ends any HtmlStyleFiles.active
    {
        let attached = origin.files
        if not attached
        {
            return
        }

        let files: *HtmlStyleFiles = attached
        let resource = origin.remote ? files.readSupplied(location, origin.directory, origin.remote) :
                       files.read(location, origin.directory, origin.root)
        if resource.text.isEmpty()
        {
            return
        }

        files.active.add(resource.version)
        files.urls.add(resource.url)
        defer
        {
            discard files.active.popBack()
            discard files.urls.popBack()
        }

        .parseSource(resource.text.toString(),
                     query,
                     parent,
                     HtmlStyleSource{files, resource.directory.toString(), origin.root, linked: true, remote: origin.remote})
    }

    private mtd parseSource(source, mediaQuery: string, parent: u32, origin: HtmlStyleSource)
    {
        .parseCount += 1
        let stripped = htmlStripCssComments(source)
        let query    = Latin1.trim(mediaQuery)
        let media    = query.count ? .addMediaCondition(query, parent) : parent
        .parseRules(stripped.toString(), media, topLevel: true, origin: origin)
    }

    private mtd addMediaCondition(query: string, parent: u32)->u32
    {
        let index = cast(u32, .media.count)
        .media.add({String.from(query), parent})
        return index
    }

    private mtd parseRules(source: string, media: u32, topLevel = false, origin: HtmlStyleSource = {})
    {
        var index = 0_u64
        var importsAllowed = topLevel
        while index < source.count
        {
            while index < source.count and isHtmlSpace(source[index])
            {
                index += 1
            }

            if index >= source.count
            {
                return
            }

            // Legacy HTML comment delimiters are ignored only in the top-level rule list.
            if topLevel and Utf8.startsWith(source[index to], "<!--")
            {
                index += 4
                continue
            }

            if topLevel and Utf8.startsWith(source[index to], "-->")
            {
                index += 3
                continue
            }

            if source[index] == '@'
            {
                index = .parseAtRule(source, index, media, origin, ref importsAllowed)
                continue
            }

            importsAllowed = false
            let brace = HtmlStyleSheet.findRuleDelimiter(source, index)
            if brace == Swag.U64.Max or source[brace] != '{'
            {
                return
            }

            var scan = brace
            let body = htmlReadBalancedBrace(source, ref scan)
            .addRules(source[index until brace], body, media, origin)
            index = scan
        }
    }

    // Finds the first rule terminator or block opening outside quotes and parentheses.
    private func findRuleDelimiter(source: string, from: u64)->u64
    {
        var index = from
        var depth = 0_u32
        while index < source.count
        {
            let character = source[index]
            switch character
            {
            case '"', '\'':
                index = htmlScanCssString(source, index).next
                continue

            case '(':
                depth += 1

            case ')':
                if depth
                {
                    depth -= 1
                }

            case '{', ';', '}':
                if not depth
                {
                    return index
                }
            }

            index += 1
        }

        return Swag.U64.Max
    }

    private mtd parseAtRule(source: string, from: u64, media: u32, origin: HtmlStyleSource, importsAllowed: *bool)->u64
    {
        var nameEnd = from + 1
        while nameEnd < source.count and (Latin1.isLetter(source[nameEnd]) or source[nameEnd] == '-')
        {
            nameEnd += 1
        }

        let name = String.from(source[from + 1 until nameEnd]).toLower()
        let end  = HtmlStyleSheet.findRuleDelimiter(source, nameEnd)
        if end == Swag.U64.Max
        {
            return source.count
        }

        if source[end] != '{'
        {
            let keyword = name.toString()
            if keyword == "import" and source[end] == ';' and deref importsAllowed and origin.files
            {
                let prelude = htmlImportPrelude(source[nameEnd until end])
                if not prelude.location.isEmpty() and (prelude.supports.isEmpty() or .supports(prelude.supports.toString()))
                {
                    .appendStyleResource(prelude.location.toString(), prelude.media, origin, media)
                }
            }
            else if keyword != "import" and keyword != "charset" and keyword != "layer"
            {
                deref importsAllowed = false
            }

            return end + 1
        }

        deref importsAllowed = false
        var scan = end
        let body = htmlReadBalancedBrace(source, ref scan)
        switch name.toString()
        {
        case "media":
            let query = .addMediaCondition(Latin1.trim(source[nameEnd until end]), media)
            .parseRules(body, query, origin: origin)

        case "layer":
            .parseRules(body, media, origin: origin)

        case "supports":
            if .supports(source[nameEnd until end])
            {
                .parseRules(body, media, origin: origin)
            }

        case "font-face":
            .fonts.add(body, media, origin)

        // The rules of a container or a scope hold only where its condition does. Neither condition
        // is evaluated, so its rules must not override the ones that hold everywhere.
        case "scope", "container":
            break
        }

        return scan
    }

    // Evaluates the condition of an `@supports` rule against what this engine lays out and paints.
    //
    // A sheet uses one to replace a fallback it wrote first, so answering yes to a feature that is
    // then ignored would lose the layout the author prepared for engines without it.
    mtd supports(condition: string, depth: u32 = 0)->bool
    {
        const DepthLimit = 16_u32
        var text = Latin1.trim(condition)
        if not text.count or depth >= DepthLimit
        {
            return false
        }

        if text.count > 3 and
           Utf8.startsWith(text, "not", .Latin1NoCase) and
           (isHtmlSpace(text[3]) or text[3] == '(')
        {
            return not .supports(text[3 to], depth + 1)
        }

        // `and` and `or` cannot be mixed without parentheses, so one operator decides the list.
        var result: bool
        var anyOf:  bool
        var first = true
        var index:  u64
        while index < text.count
        {
            while index < text.count and isHtmlSpace(text[index])
            {
                index += 1
            }

            let wordStart = index
            while index < text.count and text[index] != '(' and not isHtmlSpace(text[index])
            {
                index += 1
            }

            let word = String.from(text[wordStart until index]).toLower()
            if word == "and" or word == "or"
            {
                anyOf = word == "or"
                continue
            }

            if index >= text.count or text[index] != '('
            {
                return false
            }

            let inner = htmlReadBalanced(text, ref index)
            let holds = word.isEmpty() ? .supportsTest(inner, depth) :
                        word == "selector" ? .supportsSelector(inner) : false
            result = first ? holds : (anyOf ? result or holds : result and holds)
            first  = false
        }

        return result
    }

    // Answers one parenthesized test: a nested condition or a `property: value` declaration.
    private mtd supportsTest(test: string, depth: u32)->bool
    {
        let text = Latin1.trim(test)
        if text.count and
           (text[0] == '(' or
            Utf8.startsWith(text, "not", .Latin1NoCase) or
            Utf8.startsWith(text, "selector(", .Latin1NoCase))
        {
            return .supports(text, depth + 1)
        }

        let block = HtmlStyleSheet.parseDeclarations(text)
        if block.declarations.count != 1
        {
            return false
        }

        let declaration = ref block.declarations[0]
        let value       = String.from(declaration.value.toString()).toLower()
        switch declaration.property
        {
        case .Display:
            switch value.toString()
            {
            case "none", "contents", "block", "flow-root", "inline", "inline-block",
                 "list-item", "flex", "inline-flex", "grid", "inline-grid", "table",
                 "table-caption", "table-row-group", "table-header-group", "table-footer-group",
                 "table-row", "table-cell", "table-column", "table-column-group":
                return true

            default: return false
            }

        case .Position:
            switch value.toString()
            {
            case "static", "relative", "absolute", "fixed", "sticky": return true
            default: return false
            }

        case .Color, .BackgroundColor:
            return htmlParseColor(value.toString()).matched

        case .Width, .Height, .MinWidth, .MinHeight, .MaxWidth, .MaxHeight:
            var pool: HtmlValuePool
            return htmlParseLength(ref pool, value.toString(), {}).matched

        // A subgrid needs the tracks of its parent, which `layoutGrid` never sees.
        case .GridTemplateColumns, .GridTemplateRows:
            return not Utf8.contains(value.toString(), "subgrid") and not Utf8.contains(value.toString(), "masonry")

        default:
            return true
        }
    }

    private mtd supportsSelector(selector: string)->bool
    {
        let rule = .parseSelector(selector)
        if rule.parts.isEmpty()
        {
            return false
        }

        for part in rule.parts where part.pseudoElement == .Unsupported or part.pseudo.has(.Never)
        {
            return false
        }

        return true
    }

    // Parses one `selectors { declarations }` rule into as many rules as it lists selectors.
    private mtd addRules(prelude: string, body: string, media: u32, origin: HtmlStyleSource)
    {
        var declarations = HtmlStyleSheet.parseDeclarations(body)
        if declarations.declarations.isEmpty()
        {
            return
        }

        if origin.linked
        {
            for ref declaration in declarations.declarations where declaration.namesResource()
            {
                declaration.value = htmlResolveCssUrls(declaration.value.toString(), origin)
            }
        }

        let block     = cast(u32, .blocks.count)
        let selectors = htmlSplitValue(prelude, ','_u8)
        var added: bool
        for selector in selectors
        {
            var rule = .parseSelector(selector.toString())
            if rule.parts.isEmpty()
            {
                continue
            }

            let subject = rule.parts.backPtr()
            if subject.pseudoElement == .Unsupported
            {
                continue
            }

            rule.block = block
            rule.media = media
            rule.order = .order
            .order     += 1
            for ref part in rule.parts
            {
                part.addSpecificity(ref rule.specificity)
                rule.hover = rule.hover or part.pseudo.has(.Hover)
            }

            if rule.hover
            {
                for declaration in declarations.declarations where declaration.property == .Visibility
                {
                    .hasHoverVisibility = true
                    break
                }
            }

            let index = cast(u32, .rules.count)
            .rules.add(#move rule)
            .indexRule(index)
            added = true
        }

        if added
        {
            .blocks.add(#move declarations)
        }
    }

    // Splits a declaration body into its `name: value` pairs.
    func parseDeclarations(body: string)->HtmlDeclarationBlock
    {
        var result: #returntype
        let statements = htmlSplitValue(body, ';'_u8)
        for statement in statements
        {
            let text  = statement.toString()
            let colon = Utf8.indexOf(text, ':'_rune)
            if colon == Swag.U64.Max
            {
                continue
            }

            let property = Latin1.trim(text[0 until colon])
            var value    = Latin1.trim(text[colon + 1 to])
            if not property.count or not value.count
            {
                continue
            }

            var declaration: HtmlDeclaration
            let bang = Utf8.lastIndexOf(value, '!'_rune)
            if bang != Swag.U64.Max and Utf8.compare(Latin1.trim(value[bang + 1 to]), "important", .Latin1NoCase) == 0
            {
                declaration.important = true
                value = Latin1.trim(value[0 until bang])
            }

            // A custom property keeps the author's case, because it is a name and not a keyword.
            if Utf8.startsWith(property, "--")
            {
                declaration.property = .Custom
                declaration.name     = property
            }
            else
            {
                let lower = String.from(property).toLower()
                declaration.property = htmlPropertyFromName(lower.toString())
                if declaration.property == .Unknown
                {
                    continue
                }

                declaration.name = #move lower
            }

            declaration.value = value
            result.declarations.add(#move declaration)
        }

        return result
    }

    // Parses one complete selector chain.
    private mtd parseSelector(selector: string)->HtmlRule
    {
        var result: #returntype
        var index = 0_u64

        // Whitespace only separates compound selectors; the descendant relation is what stands
        // when no explicit combinator was written between two of them.
        var combinator = HtmlCombinator.Descendant

        while index < selector.count
        {
            let character = selector[index]
            if isHtmlSpace(character)
            {
                index += 1
                continue
            }

            switch character
            {
            case '>':
                combinator = .Child
                index      += 1
                continue

            case '+':
                combinator = .NextSibling
                index      += 1
                continue

            case '~':
                combinator = .LaterSibling
                index      += 1
                continue
            }

            let compound = .parseCompound(selector, ref index)
            if not compound.matched
            {
                result.parts.clear()
                return result
            }

            var part = compound.part
            part.combinator = combinator
            result.parts.add(#move part)
            combinator = .Descendant
        }

        return result
    }

    // Parses everything a compound selector holds, stopping at the next combinator.
    private mtd parseCompound(selector: string, index: *u64)->struct { part: HtmlSelectorPart, matched: bool }
    {
        var result: #returntype
        var read:   bool

        while deref index < selector.count
        {
            let character = selector[deref index]
            if isHtmlSpace(character) or character == '>' or character == '+' or character == '~'
            {
                break
            }

            switch character
            {
            case '*':
                deref index += 1
                read        = true

            case '#':
                deref index    += 1
                result.part.id = HtmlStyleSheet.readIdentifier(selector, index)
                read           = true

            case '.':
                deref index += 1
                result.part.classes.add(HtmlStyleSheet.readIdentifier(selector, index))
                read = true

            case '[':
                if not .readAttributeSelector(ref result.part, selector, index)
                {
                    return result
                }

                read = true

            case ':':
                if not .readPseudo(ref result.part, selector, index)
                {
                    return result
                }

                read = true

            default:
                if not HtmlStyleSheet.isNameByte(character) and character != '\\'
                {
                    return result
                }

                var name = HtmlStyleSheet.readIdentifier(selector, index)
                result.part.tag = name.toLower()
                read = true
            }
        }

        result.matched = read
        return result
    }

    // Reports whether a byte belongs to a name as it stands, which all those of a character beyond ASCII do.
    private func isNameByte(byte: u8)->bool => byte >= 0x80 or Latin1.isLetterOrDigit(byte) or byte == '-' or byte == '_'

    // Reads a name, whose escapes stand for the characters that a name cannot hold otherwise, as in `.md\:wide`.
    private func readIdentifier(selector: string, index: *u64)->String
    {
        var result: #returntype
        var at     = deref index
        var copied = at
        while at < selector.count
        {
            if HtmlStyleSheet.isNameByte(selector[at])
            {
                at += 1
                continue
            }

            if selector[at] != '\\' or at + 1 == selector.count
            {
                break
            }

            result.append(selector[copied until at])
            at += 1
            let codePoint = htmlReadCssEscape(selector, ref at)
            if codePoint
            {
                result.append(codePoint)
            }

            copied = at
        }

        result.append(selector[copied until at])
        deref index = at
        return result
    }

    private mtd readAttributeSelector(part: *HtmlSelectorPart, selector: string, index: *u64)->bool
    {
        // A bracket inside a quoted value does not end the selector.
        var close = deref index
        while close < selector.count and selector[close] != ']'
        {
            close = selector[close] == '"' or selector[close] == '\'' ? htmlScanCssString(selector, close).next : close + 1
        }

        if close >= selector.count
        {
            return false
        }

        let body = Latin1.trim(selector[deref index + 1 until close])
        deref index = close + 1

        var attribute: HtmlAttributeSelector
        var nameEnd = 0_u64
        while nameEnd < body.count and HtmlStyleSheet.isNameByte(body[nameEnd])
        {
            nameEnd += 1
        }

        if not nameEnd
        {
            return false
        }

        attribute.name = String.from(body[0 until nameEnd]).toLower()
        var rest = Latin1.trim(body[nameEnd to])
        if not rest.count
        {
            part.attributes.add(#move attribute)
            return true
        }

        var valueStart = 1_u64
        switch rest[0]
        {
        case '=': attribute.match = .Equals
        case '~': attribute.match = .Includes
        case '|': attribute.match = .DashMatch
        case '^': attribute.match = .Prefix
        case '$': attribute.match = .Suffix
        case '*': attribute.match = .Contains
        default:  return false
        }

        if attribute.match != .Equals
        {
            if rest.count < 2 or rest[1] != '='
            {
                return false
            }

            valueStart = 2
        }

        var value = Latin1.trim(rest[valueStart to])

        // A case-insensitivity flag is accepted and ignored, because a document that carries one
        // still selects the same element in practice.
        if value.count >= 2 and (Utf8.endsWith(value, " i") or Utf8.endsWith(value, " I"))
        {
            value = Latin1.trim(value[0 until value.count - 2])
        }

        if value.count >= 2 and (value[0] == '"' or value[0] == '\'')
        {
            if htmlScanCssString(value, 0, ref attribute.value).next != value.count
            {
                return false
            }
        }
        else
        {
            attribute.value = value
        }

        part.attributes.add(#move attribute)
        return true
    }

    private mtd readPseudo(part: *HtmlSelectorPart, selector: string, index: *u64)->bool
    {
        deref index += 1
        var element = false
        if deref index < selector.count and selector[deref index] == ':'
        {
            element     = true
            deref index += 1
        }

        let name = HtmlStyleSheet.readIdentifier(selector, index).toLower()
        var argument: String
        if deref index < selector.count and selector[deref index] == '('
        {
            var scan = deref index
            argument    = htmlReadBalanced(selector, ref scan)
            deref index = scan
        }

        if element
        {
            switch name.toString()
            {
            case "before": part.pseudoElement = .Before
            case "after":  part.pseudoElement = .After
            case "marker": part.pseudoElement = .Marker
            default:       part.pseudoElement = .Unsupported
            }

            return true
        }

        // A vendor-prefixed pseudo-class describes a host widget this engine does not build.
        if Utf8.startsWith(name.toString(), "-")
        {
            part.pseudo.add(.Never)
            return true
        }

        switch name.toString()
        {
        case "root":
            part.pseudo.add(.Root)

        case "first-child":
            part.pseudo.add(.FirstChild)

        case "last-child":
            part.pseudo.add(.LastChild)

        case "only-child":
            part.pseudo.add(.OnlyChild)

        case "first-of-type":
            part.pseudo.add(.FirstOfType)

        case "last-of-type":
            part.pseudo.add(.LastOfType)

        case "empty":
            part.pseudo.add(.Empty)

        case "target":
            part.pseudo.add(.Target)
            .hasTargetSelectors = true

        case "checked":
            part.pseudo.add(.Checked)

        case "disabled":
            part.pseudo.add(.Disabled)

        case "hover":
            part.pseudo.add(.Hover)

        case "focus", "focus-visible", "focus-within", "active":
            part.pseudo.add(.Never)

        case "before":
            part.pseudoElement = .Before

        case "after":
            part.pseudoElement = .After

        case "not":
            let first = cast(u32, .subParts.count)
            if not .addSubSelectors(argument.toString())
            {
                return false
            }

            part.rejectFirst = first
            part.rejectCount = cast(u32, .subParts.count) - first

        case "is", "where", "matches", "any":
            let first = cast(u32, .subParts.count)
            if not .addSubSelectors(argument.toString())
            {
                return false
            }

            part.acceptFirst = first
            part.acceptCount = cast(u32, .subParts.count) - first

        case "nth-child":
            HtmlStyleSheet.applyNth(part, argument.toString(), ofType: false)

        case "nth-of-type":
            HtmlStyleSheet.applyNth(part, argument.toString(), ofType: true)

        // A condition the engine cannot decide is refused rather than granted: applying a state
        // rule to every element is a worse answer than applying it to none. Everything left
        // unlisted — `:enabled`, `:link`, `:visited` and their kind — always holds here, and
        // needs no record.
        case "has", "nth-last-child", "nth-last-of-type", "only-of-type", "lang",
             "dir", "placeholder-shown", "indeterminate", "required", "optional",
             "invalid", "valid", "in-range", "out-of-range", "autofill", "modal",
             "popover-open", "user-invalid", "open", "fullscreen", "picture-in-picture":
            part.pseudo.add(.Never)
        }

        return true
    }

    // Reads the compound selectors of a functional pseudo-class into the shared pool.
    private mtd addSubSelectors(argument: string)->bool
    {
        var added: bool
        let first        = .subParts.count
        let alternatives = htmlSplitValue(argument, ','_u8)
        for alternative in alternatives
        {
            var scan     = 0_u64
            let compound = .parseCompound(alternative.toString(), ref scan)
            if not compound.matched
            {
                continue
            }

            while scan < alternative.count and isHtmlSpace(alternative[scan])
            {
                scan += 1
            }

            if scan != alternative.count
            {
                // The pool represents compounds only. Reject a complex argument instead of
                // applying its first compound to a different set of elements.
                .subParts.resize(first)
                return false
            }

            var part = compound.part
            .subParts.add(#move part)
            added = true
        }

        return added
    }

    // Parses the full `an+b` grammar: `odd`, `even`, a bare index, `3n`, `2n+1`, `-n+3`, with or
    // without spaces around the sign. A form that does not parse matches nothing, which is what
    // an invalid selector argument means.
    private func applyNth(part: *HtmlSelectorPart, argument: string, ofType: bool)
    {
        var compact: String
        for character in Latin1.trim(argument) where not isHtmlSpace(character)
        {
            compact.append(Latin1.toLower(character))
        }

        var a, b:    s32
        var matched: bool
        switch compact.toString()
        {
        case "odd":
            a       = 2
            b       = 1
            matched = true

        case "even":
            a       = 2
            matched = true

        default:
            let text = compact.toString()
            let n    = Utf8.indexOf(text, 'n'_rune)
            if n == Swag.U64.Max
            {
                let number = htmlParseNumber(text)
                if number.eat == text.count
                {
                    b       = cast(s32, number.value)
                    matched = true
                }
            }
            else
            {
                let aPart = text[0 until n]
                matched = true
                if not aPart.count or aPart == "+"
                {
                    a = 1
                }
                else if aPart == "-"
                {
                    a = -1
                }
                else
                {
                    let number = htmlParseNumber(aPart)
                    if number.eat == aPart.count
                    {
                        a = cast(s32, number.value)
                    }
                    else
                    {
                        matched = false
                    }
                }

                let bPart = text[n + 1 to]
                if bPart.count and matched
                {
                    let number = htmlParseNumber(bPart)
                    if number.eat == bPart.count
                    {
                        b = cast(s32, number.value)
                    }
                    else
                    {
                        matched = false
                    }
                }
            }
        }

        if not matched
        {
            part.pseudo.add(.Never)
            return
        }

        part.nthA = a
        part.nthB = b
        part.pseudo.add(ofType ? HtmlPseudoClass.NthOfType : HtmlPseudoClass.Nth)
    }
}

// Reads the text of a `{ ... }` body whose opening brace `scan` addresses, leaving `scan` after
// the closing one.
private func htmlReadBalancedBrace(source: string, scan: *u64)->string
{
    let start = deref scan + 1
    var depth = 1_u32
    var index = start

    while index < source.count and depth
    {
        let character = source[index]
        switch character
        {
        case '"', '\'':
            index = htmlScanCssString(source, index).next
            continue

        case '{':
            depth += 1

        case '}':
            depth -= 1
        }

        if depth
        {
            index += 1
        }
    }

    deref scan = Math.min(index + 1, source.count)
    return source[start until Math.min(index, source.count)]
}
