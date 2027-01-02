#global public
#global namespace Markdown

using Core, Pixel

private const StreamChunkSize    = 8 * 1024_u64
private const RevealContextSize  = 64 * 1024_u64
private const ReverseContextSize = 32 * 1024_u64
private const RevealChunkSize    = RevealContextSize + StreamChunkSize
private const ResidentSourceSize = 256 * 1024_u64

// A short in-memory document is laid out to its end, so its scroll range and its selection are exact.
private const WholeSourceSize = 64 * 1024_u64

// Includes the viewport: five complete screens remain ready ahead of a continuous scroll.
private const StreamLookAhead   = 6.0
private const StreamFrameBudget = 3_000_u64
private const StreamBlockBudget = 8_u32

// A jump gets one bounded frame to prepare its visible blocks; reserves keep the smaller budget.
private const SeekFrameBudget = 12_000_u64
private const SeekBlockBudget = 64_u32

// Selects the theme color used by a document rule.
enum RuleColor
{
    Border       // Use the theme's edit border color.
    Text         // Use the theme's primary text color.
    RichText     // Use the theme's first rich-text palette slot.
}

// Controls the reading measure and typography of a [[Gui.Markdown.View]].
//
// Colors resolve from the active [[Gui.Theme]], including local theme-sheet overrides.
// Optional typefaces give a document its own typography without changing application chrome.
struct Style
{
    public
    {
        maxContentWidth:      f32     = 860                    // Widest document column, in logical pixels.
        horizontalInset:      f32     = 48                     // Minimum room kept on each side of the document column.
        topInset:             f32     = 38                     // Space before the first document block.
        bottomInset:          f32     = 34                     // Space after the last document block.
        bodyFontSize:         u32     = 16                     // Body-text draw size, in logical pixels.
        codeFontSize:         u32     = 14                     // Fixed-width code and table draw size, in logical pixels.
        mathFontSize:         u32     = 22                     // Base draw size of Pixel mathematical layout.
        heading1FontSize:     u32     = 36                     // Level-one heading draw size, in logical pixels.
        heading2FontSize:     u32     = 28                     // Level-two heading draw size, in logical pixels.
        heading3FontSize:     u32     = 24                     // Level-three heading draw size, in logical pixels.
        heading4FontSize:     u32     = 20                     // Level-four heading draw size, in logical pixels.
        heading5FontSize:     u32     = 16                     // Level-five heading draw size, in logical pixels.
        heading6FontSize:     u32     = 16                     // Level-six heading draw size, in logical pixels.
        headingTopSpacing:    [6] u32 = [0, 0, 2, 2, 2, 2]     // Space before heading levels one through six, in logical pixels.
        headingBottomSpacing: [6] u32 = [8, 8, 2, 2, 2, 2]     // Space after heading levels one through six, in logical pixels.
        lineHeight:           f32     = 1.6                    // Minimum body line height, relative to the active font.

        // Optional line-box heights in logical pixels; zero retains font-relative line height.
        //
        // Glyphs taller than the requested box still fit without clipping. Heading entries
        // correspond to levels one through six; code also covers fixed-width table text.
        bodyLineHeight:     f32         // Body line-box height, or zero for font-relative leading.
        codeLineHeight:     f32         // Fixed-width line-box height, or zero for font-relative leading.
        headingLineHeights: [6] f32     // Line-box heights for heading levels one through six.

        // Collapsing top and bottom block margins, in logical pixels.
        //
        // A negative component retains the default padded layout. With two nonnegative
        // components, adjacent margins take their maximum, and heading spacing becomes
        // external margins instead of padding. The first block keeps its top margin.
        blockMargins: Math.Vector2 = {-1, -1}

        // Heading underline widths, in logical pixels: zero omits a rule, negative fills the column.
        headingRuleWidths:      [6] f32
        headingRuleColor:       RuleColor           = .Border              // Theme color of heading underlines.
        headingRulePadding:     [6] f32                                    // Space between heading text and its underline, in logical pixels.
        quotePadding:           Math.Vector4        = {18, 10, 10, 10}     // Left, top, right and bottom quote insets, in logical pixels.
        quoteRuleWidth:         f32                 = 3                    // Width of the quote's leading rule, in logical pixels; zero omits it.
        quoteRuleColor:         RuleColor           = .RichText            // Theme color of the quote's leading rule.
        quoteRuleInset:         f32                 = 8                    // Room above and below the quote's leading rule, in logical pixels.
        quoteIndent:            f32                                        // Extra room before the quote's rule and text, in logical pixels.
        quoteFontStyle:         FontFamilyStyle     = .Regular             // Base font style of quoted text.
        headingAlignment:       StringHorzAlignment = .Left                // Horizontal alignment of headings.
        headingAlignmentLevels: u32                 = 6                    // Leading heading levels using headingAlignment; remaining levels align left.
        imageAlignment:         StringHorzAlignment = .Left                // Horizontal alignment of paragraphs containing one image and no other text.

        // Horizontal alignment of body paragraphs.
        //
        // `Justify` spreads the spaces of every wrapped line so both edges of the column are
        // flush. A line the author ended, and the last line of a paragraph, keep their natural
        // width; a line whose spaces would have to stretch past twice the line height is left
        // ragged rather than pulled apart. Headings, lists, quotes, tables and code are never
        // justified.
        paragraphAlignment: StringHorzAlignment = .Left

        // Optional body faces indexed by [[Pixel.FontFamilyStyle]].
        //
        // All face arrays borrow from Pixel's process-wide typeface cache.
        // A missing body or code slot uses the corresponding GUI theme face;
        // a missing heading slot uses the body face. Sizes remain controlled by this style.
        #[Swag.View]
        bodyTypeFaces:     [FontFamilyStyle.count] maybe *const TypeFace
        #[Swag.View]
        headingTypeFaces:  [FontFamilyStyle.count] maybe *const TypeFace     // Heading faces, with body-face fallback.
        #[Swag.View]
        codeTypeFaces:     [FontFamilyStyle.count] maybe *const TypeFace     // Code faces, with fixed-width theme fallback.
        headingFontStyles: [6] FontFamilyStyle = [.Bold, .Bold, .Bold, .Bold, .Bold, .Bold]     // Base style for heading levels one through six.
    }
}

impl Style
{
    // Returns the document style that follows the active GUI theme.
    func theme()->Style => {}
}

internal struct VisualBlock
{
    #[Swag.View]
    late wnd:   *Wnd
    #[Swag.View]
    inline:     maybe *InlineView
    #[Swag.View]
    table:      maybe *TableView
    #[Swag.View]
    html:       maybe *HtmlView
    kind:       BlockKind
    searchText: String

    // Where this block starts in the reading order of the document's text views. A block that
    // owns none — a formula, an embedded page — sits between the view before it and this index,
    // which is how a selection crossing it knows it was crossed.
    orderIndex:   u64
    sourceOffset: u64
}

internal impl VisualBlock
{
    // Removes the search mark from the text view the block holds, whichever kind it is.
    mtd clearSearchHighlight()
    {
        .inline?.clearSearchHighlight()
        .table?.clearSearchHighlight()
        .html?.clearSearchHighlight()
    }

    // Counts rendered occurrences, or one match for a text-only block.
    mtd searchMatchCount(text: string)->u64
    {
        if .inline
        {
            return .inline.searchMatchCount(text)
        }

        if .table
        {
            return .table.searchMatchCount(text)
        }

        if .html
        {
            return .html.searchMatchCount(text)
        }

        return not .searchText.isEmpty() and
               Utf8.indexOf(.searchText.toString(), text, 0, .Latin1NoCase) != Swag.U64.Max ? 1 : 0
    }

    // Reports the highlighted range in surface coordinates.
    mtd searchMatchRect(result: *Math.Rectangle)->bool
    {
        if .inline
        {
            return .inline.searchMatchRect(result)
        }

        if .table
        {
            return .table.searchMatchRect(result)
        }

        return .html != null and .html.searchMatchRect(result)
    }

    // Highlights a rendered occurrence; text-only blocks can only be scrolled into view.
    mtd highlightText(text: string, occurrence: u64)->bool
    {
        if .inline
        {
            return .inline.highlightText(text, occurrence)
        }

        if .table
        {
            return .table.highlightText(text, occurrence)
        }

        if .html
        {
            return .html.findTextOccurrence(text, occurrence)
        }

        return occurrence == 0 and .searchMatchCount(text) != 0
    }

    // Highlights a range of the block's text, which [[Gui.Markdown.readText]] measures. A formula has none.
    mtd highlightRange(start, end: u64)->bool
    {
        if .inline
        {
            return .inline.highlightRange(start, end)
        }

        if .table
        {
            return .table.highlightRange(start, end)
        }

        return .html != null and .html.revealText(start, end - start)
    }

    // Retires text rasters owned by this block, including table-cell views.
    mtd releaseRenderCaches()
    {
        .inline?.releaseRenderCache()
        if .table
        {
            for ref cell in .table.cells
            {
                cell.view.releaseRenderCache()
            }
        }
    }
}

// One end of a document selection: a rendered text view, and a byte offset into its text.
//
// The pair is a document position rather than a laid-out one, so it survives a relayout, a theme
// change and a reading-width change; only rebuilding the blocks retires it.
private func textOccurrenceCount(source, text: string)->u64
{
    if not text.count
    {
        return 0
    }

    var result: u64
    var from:   u64
    for
    {
        let match = Utf8.indexOf(source, text, from, .Latin1NoCase)
        if match == Swag.U64.Max
        {
            return result
        }

        result += 1
        from   = match + text.count
    }
}

internal struct SelectionPoint
{
    view = Swag.U64.Max
    offset: u64
}

internal struct SelectionSourceSpan
{
    limited: bool
    start:   u64
    end:     u64
}

// The passage a search shows, which outlives the blocks that streaming retires and rebuilds.
private struct SearchPassage
{
    blockOffset = Swag.U64.Max     // Source offset of its block; the greatest value names no passage.
    start: u64     // Where it begins and ends in the text of that block.
    end:   u64
}

// A Markdown document held in memory, prepared once and laid out as it is read.
//
// The text names an embedded image by its index, as in `![Figure](data:0)`, so the length of its
// encoded bytes never weighs on the position of the text around it.
struct Source
{
    public
    {
        text:   String             // UTF-8 Markdown source.
        images: Array!{String}     // Complete `data:` URIs the text names by index.
    }
}

private impl Source
{
    // Returns up to `maxBytes` of source from `offset`, without splitting an encoded rune.
    mtd const chunk(offset, maxBytes: u64)->String
    {
        let text = .text.toString()
        if offset >= text.count
        {
            return {}
        }

        var end = Math.min(offset + maxBytes, text.count)
        while end < text.count and (text[end] & 0xC0) == 0x80
        {
            end -= 1
        }

        return String.from(text[offset until end])
    }

    // Replaces the image indices of a parsed block with the images they name.
    mtd const resolveImages(block: *Block)
    {
        const Marker = "<src>data:"
        if .images.isEmpty() or not Utf8.contains(block.text, Marker)
        {
            return
        }

        let text = block.text.toString()
        var resolved:    String
        var copiedUntil: u64
        for
        {
            let found = Utf8.indexOf(text, Marker, copiedUntil)
            if found == Swag.U64.Max
            {
                break
            }

            let start = found + Marker.count
            var end   = start
            while end < text.count and Latin1.isDigit(text[end])
            {
                end += 1
            }

            let index = Utf8.startsWith(text[end to], "</src>") ? catch StrConv.toU64(text[start until end]) orelse Swag.U64.Max : Swag.U64.Max
            if index < .images.count
            {
                resolved    += text[copiedUntil until found + "<src>".count]
                resolved    += .images[index]
                copiedUntil = end
            }
            else
            {
                resolved    += text[copiedUntil until start]
                copiedUntil = start
            }
        }

        resolved   += text[copiedUntil to]
        block.text = #move resolved
    }
}

// Displays Markdown as a themed, read-only document with progressive UTF-8 file loading.
//
// [[Gui.Markdown.View.createText]] renders in-memory source at once, while
// [[Gui.Markdown.View.createSource]] and [[Gui.Markdown.View.createFile]] lay out the part being
// read of a source of any size, held in memory or streamed from a file.
// Mathematics use [[Pixel.MathExpression]]. Inline mathematics follow the document font;
// display mathematics use the active theme font.
#[Swag.ReflectPublic]
struct View
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigLinkActivated: SigArray!{func||(*Wnd, string)}     // Emitted when a rendered link is activated.
        sigLoadFailed:    SigArray!{func||(*Wnd, string)}     // Emitted with the exact reason when progressive file loading stops.
        sigScrolled:      SigArray!{func||(*Wnd)}             // Emitted after the document moved under the view.

        readonly
        {
            documentStyle: Style      // Active document typography and reading measure.
            failureReason: String     // File-loading explanation, or empty while loading remains valid.
        }
    }

    late
    {
        #[Swag.View]
        scroll: *ScrollWnd
        #[Swag.View]
        body:   *Wnd
    }

    fenceHighlighter:             maybe FenceHighlighter
    stream:                       File.FileStream
    fileName:                     String
    fileSize:                     u64
    source:                       Source     // Text and images of an in-memory streamed document.
    streamsSource:                bool       // Whether `source` replaces the file stream.
    bytesRead:                    u64
    residentStart:                u64
    virtualOrigin:                f32
    virtualHeight:                f32
    pendingSearch:                String
    pendingSearchOccurrence:      u64
    searchQuery:                  String
    searchPassage:                SearchPassage
    searchMatchOccurrenceInBlock: u64
    pendingSeek:                  bool
    pendingSeekOffset:            u64
    pendingSeekPreservesPosition: bool
    seekPreviousPosition:         Math.Point
    prioritizeViewport:           bool
    retainedBlocks:               Array!{VisualBlock}
    retainedOrigin:               f32
    retainedHeight:               f32
    replacementAnchorOffset:      u64 = Swag.U64.Max
    replacementAnchorY:           f32
    replacementAnchored:          bool
    waitingScroll:                bool
    wheelScrolling:               bool
    waitingScrollTarget:          Math.Point
    sourceCarry:                  String
    sourceDone:                   bool
    pendingBlocks:                Array!{Block}
    pendingIndex:                 u64
    imageTask:                    Swag.Task
    pendingImages:                HtmlImageCache
    pendingImageSources:          Array!{String}
    pendingImageIndex:            u64 = Swag.U64.Max
    #[Swag.View]
    loadTimer:                    maybe *Timer
    contentHeight:                f32
    jumpToEnd:                    bool
    hasPendingTarget:             bool
    pendingTarget:                f32
    pendingTargetOffset:          u64 = Swag.U64.Max
    pendingHeadingOffset:         u64 = Swag.U64.Max
    repositioning:                bool
    searchBlockIndex:             u64 = Swag.U64.Max
    documentThemeColors:          String
    blocks:                       Array!{VisualBlock}

    // Every text view of the document in reading order, and the two ends of the reader's
    // selection over them. The anchor is where the press landed and the caret follows the
    // pointer; normalization into reading order happens on read.
    inlineOrder:     Array!{*InlineView}
    selAnchor:       SelectionPoint
    selCaret:        SelectionPoint
    selecting:       bool
    selectsWhole:    bool     // Whether the selection is the whole streamed source, laid out or not.
    selectionSource: SelectionSourceSpan
    #[Swag.View]
    selectionToast:  maybe *Toast
    copyTask:        Swag.Task
    copiedText:      String
}

private func applyThemeColors(wnd: *Wnd, colors: string)
{
    wnd.style.setStyleSheetColors(colors)

    // Embedded HTML resolves its own cascade before the next paint computes dirty window styles.
    wnd.computeStyle()
    for child in wnd.children
    {
        applyThemeColors(child, colors)
    }
}

private func blockGap(kind: BlockKind)->f32
{
    switch kind
    {
    case .Heading1: return 26
    case .Heading2: return 22
    case .Heading3, .Heading4, .Heading5, .Heading6: return 16

    case .Code, .Table, .Html, .Math, .Quote, .TableOfContents, .AlertNote,
         .AlertTip, .AlertImportant, .AlertWarning, .AlertCaution:
        return 20

    case .Footnote: return 8
    case .Rule:     return 24
    default:        return 14
    }
}

private func htmlStyle(documentStyle: Style)->HtmlStyle
{
    var result: #returntype
    result.bodyFontSize = documentStyle.bodyFontSize
    result.codeFontSize = documentStyle.codeFontSize
    return result
}

// `frontmatter` says that `source` begins the document, whose front matter no window may cut.
internal func streamBoundary(source: string, frontmatter = false)->u64
{
    var metadataEnd = 0_u64
    let head        = Utf8.startsWith(source, "\uFEFF") ? source[3 to] : source
    if frontmatter and Utf8.startsWith(head, "---")
    {
        let lines    = Tokenize.splitLines(head)
        let metadata = scanFrontMatter(lines.toSlice())
        if metadata.opens
        {
            if not metadata.close
            {
                return 0
            }

            metadataEnd = cast(u64, lines[metadata.close].buffer - source.buffer)
        }
    }

    var result       = 0_u64
    var lineStart    = 0_u64
    var fenceMarker  = 0_u8
    var fenceLength  = 0_u32
    var mathDelimiter: string = ""
    var html:          bool
    var htmlDocument = HtmlDocument.create()
    var htmlParser:    HtmlParser

    for value, index in source where value == '\n'
    {
        if lineStart < metadataEnd
        {
            lineStart = index + 1
            continue
        }

        let line    = source[lineStart until index]
        let trimmed = Latin1.trim(line)
        let fence   = parseFence(line)
        if mathDelimiter.count and endsUnclosedMath(line)
        {
            mathDelimiter = ""
        }

        if not html and
           not fenceMarker and
           not mathDelimiter.count and
           isHtmlBlockStart(line)
        {
            htmlDocument = HtmlDocument.create()
            htmlParser.start(ref htmlDocument, .Fragment)
            html = true
        }

        if html
        {
            if not trimmed.count and htmlParser.stack.count == 1 and not htmlParser.hasPendingSource()
            {
                html = false
            }
            else
            {
                htmlParser.feed(line)
                htmlParser.feed("\n")
            }
        }
        else if mathDelimiter.count
        {
            if displayMathEnd(trimmed, mathDelimiter) != Swag.U64.Max
            {
                mathDelimiter = ""
            }
        }
        else if fence.found and not fenceMarker
        {
            fenceMarker = fence.marker
            fenceLength = fence.length
        }
        else if fence.found and
                fence.marker == fenceMarker and
                fence.length >= fenceLength and
                not fence.info.count
        {
            fenceMarker = 0
        }
        else if not fenceMarker
        {
            let delimiter = displayMathDelimiter(trimmed)
            if delimiter.count and displayMathEnd(trimmed[delimiter.count to], delimiter) == Swag.U64.Max
            {
                mathDelimiter = delimiter
            }
        }

        if not html and not fenceMarker and not mathDelimiter.count and not trimmed.count
        {
            result = index + 1
        }

        lineStart = index + 1
    }

    return result
}

private func takeStreamSource(source: *String, sourceDone, frontmatter: bool)->String
{
    if source.isEmpty()
    {
        return {}
    }

    let boundary = sourceDone ? source.length : streamBoundary(source.toString(), frontmatter)

    if not boundary
    {
        return {}
    }

    let result    = String.from(source.toString()[0 until boundary])
    var remaining = String.from(source.toString()[boundary to])
    deref source = #move remaining
    return result
}

private impl View
{
    // Keeps retained text rasters around the viewport for a quick wheel reversal, while bounding
    // their device memory independently of the progressively loaded source reserve.
    mtd trimRenderCaches(positionY: f32)
    {
        let viewport = .scroll.paddedClientRect()
        let keepTop  = positionY - viewport.height
        let keepEnd  = positionY + viewport.height * 2
        for ref block in .blocks where block.wnd.position.bottom() < keepTop or block.wnd.position.y > keepEnd
        {
            block.releaseRenderCaches()
        }
    }

    mtd documentGeometry()->struct { x: f32, width: f32 }
    {
        let viewport = .scroll.paddedClientRect()
        let width    = Math.min(Math.max(viewport.width - .documentStyle.horizontalInset * 2, 280), .documentStyle.maxContentWidth)
        return {x: Math.max((viewport.width - width) * 0.5, 16), width: width}
    }

    mtd const renderedSourceEnd()->u64
    {
        if .pendingIndex < .pendingBlocks.count
        {
            return .pendingBlocks[.pendingIndex].sourceOffset
        }

        return .bytesRead - Math.min(.bytesRead, .sourceCarry.length)
    }

    mtd updateDocumentSize()
    {
        // Clamping after a new extent is layout work, not a reader's scrollbar gesture.
        // It must not replace the heading or search destination being prepared.
        let wasRepositioning = .repositioning
        .repositioning = true
        defer .repositioning = wasRepositioning

        let viewport        = .scroll.paddedClientRect()
        var loadedHeight    = .contentHeight + .documentStyle.bottomInset
        var estimatedHeight = loadedHeight

        // Estimate from blocks that actually have geometry. Bytes read ahead of those blocks
        // otherwise make the scrollbar start much too short and grow during every seek.
        let renderedEnd = .renderedSourceEnd()
        let consumed    = renderedEnd > .residentStart ? renderedEnd - .residentStart : 0
        if consumed and (renderedEnd < .fileSize or .residentStart)
        {
            let residentHeight = Math.max(loadedHeight - .virtualOrigin, 1)
            .virtualHeight  = Math.max(residentHeight * cast(f32, .fileSize) / cast(f32, consumed), .virtualHeight)
            estimatedHeight = Math.max(.virtualHeight, loadedHeight)
        }

        if .hasPendingTarget and .pendingTargetOffset != Swag.U64.Max and .fileSize
        {
            .pendingTarget = .virtualHeight * cast(f32, .pendingTargetOffset) / cast(f32, .fileSize)

            // An estimated seek must move its source origin with the same estimate. Otherwise
            // the target can grow beyond all the blocks that were prepared to cover it.
            let origin = .virtualHeight * cast(f32, .residentStart) / cast(f32, .fileSize)
            let shift  = origin - .virtualOrigin
            if shift != 0
            {
                for ref block in .blocks
                {
                    block.wnd.move(block.wnd.position.x, block.wnd.position.y + shift)
                }

                .virtualOrigin  = origin
                .contentHeight  += shift
                loadedHeight    += shift
                estimatedHeight = Math.max(estimatedHeight, loadedHeight)
            }
        }

        // Once the file tail is laid out, its measured end replaces the byte-based estimate.
        if .fileSize and not .hasUnloadedSource()
        {
            .virtualHeight  = loadedHeight
            estimatedHeight = loadedHeight
        }

        // Refine estimates without publishing incomplete replacement geometry to the viewport.
        if not .retainedBlocks.isEmpty()
        {
            return
        }

        let height   = Math.max(estimatedHeight, viewport.height)
        let position = .scroll.scrollPosition()
        let target   = .scroll.scrollTarget()
        .scroll.setScrollSize(viewport.width, height)
        if target != position and .scroll.scrollTarget() != target
        {
            .scroll.smoothScrollTo(target)
        }
    }

    mtd blockMargins(kind: BlockKind)->Math.Vector2
    {
        if kind >= .Heading1 and kind <= .Heading6
        {
            let index = cast(u32, kind) - cast(u32, BlockKind.Heading1)
            return Math.Vector2{.documentStyle.headingTopSpacing[index], .documentStyle.headingBottomSpacing[index]}
        }

        return .documentStyle.blockMargins
    }

    mtd placeBlock(block: *VisualBlock, index: u64, x, width: f32, y: *f32)
    {
        let collapse = .documentStyle.blockMargins.x >= 0 and .documentStyle.blockMargins.y >= 0
        if collapse
        {
            let previousBottom = index > 0 ? .blockMargins(.blocks[index - 1].kind).y : 0
            deref y += Math.max(.blockMargins(block.kind).x - previousBottom, 0)
        }

        // Retain the current height while measuring. Collapsing an embedded HTML view first
        // makes it lay out once at zero height and again at its final size.
        block.wnd.setPosition(Math.Rectangle{x, deref y, width, block.wnd.position.height})
        if block.kind == .Math
        {
            block.wnd.resize(width, assume cast (*MathView, block.wnd).preferredHeight())
        }
        else if block.kind == .Table
        {
            block.wnd.resize(width, block.table!.preferredHeight(width))
        }
        else if block.kind == .Html
        {
            block.wnd.resize(width, block.html!.embeddedHeight(width))
        }
        else
        {
            block.wnd.resize(width, block.inline!.preferredHeight(width))
        }

        let gap = collapse ? .blockMargins(block.kind).y : blockGap(block.kind)
        deref y += block.wnd.position.height + gap
    }

    internal mtd layoutDocument(preservePosition = false)
        where ends any Application.animator.animations
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends any InlineView.lines
        where ends any TableView.columnWidths
        where ends any TableView.rowHeights
    {
        let viewport = .scroll.paddedClientRect()
        if viewport.width <= 0
        {
            return
        }

        let wasRepositioning = .repositioning
        .repositioning = .repositioning or preservePosition
        defer .repositioning = wasRepositioning

        // Keep the first visible block at the same relative reading position when metrics change.
        let position = .scroll.scrollPosition()
        var anchor: maybe *Wnd
        var anchorY, anchorHeight: f32
        var fraction = 0_f32
        if preservePosition and position.y > 0
        {
            for block in .blocks where block.wnd.position.bottom() > position.y
            {
                anchor       = block.wnd
                anchorY      = block.wnd.position.y
                anchorHeight = block.wnd.position.height
                fraction     = (position.y - block.wnd.position.y) / Math.max(block.wnd.position.height, 1)
                break
            }
        }

        let geometry = .documentGeometry()
        var y        = .virtualOrigin + .documentStyle.topInset
        for ref block, index in .blocks
        {
            .placeBlock(block, index, geometry.x, geometry.width, ref y)
        }

        .contentHeight = y
        .updateDocumentSize()

        // An unchanged layout must not cancel an animated or deferred scroll destination.
        if anchor and (anchor.position.y != anchorY or anchor.position.height != anchorHeight)
        {
            .scroll.setScrollPos(position.x, anchor.position.y + fraction * anchor.position.height)
        }
    }

    // Once the reading column is capped, a wider monitor only changes its horizontal placement.
    mtd resizeDocument()
    {
        let geometry = .documentGeometry()
        if not .blocks.isEmpty() and
           .retainedBlocks.isEmpty() and
           .blocks[0].wnd.position.width == Math.round(geometry.width)
        {
            for block in .blocks
            {
                block.wnd.move(geometry.x, block.wnd.position.y)
            }

            .updateDocumentSize()
            return
        }

        .layoutDocument(preservePosition: true)
    }

    mtd appendBlock(block: Block)
    {
        var visual: VisualBlock
        visual.kind         = block.kind
        visual.searchText   = block.text
        visual.orderIndex   = .inlineOrder.count
        visual.sourceOffset = block.sourceOffset
        if block.kind == .Math
        {
            let math = MathView.create(me, .body, block.text.toString())
            if math
            {
                visual.wnd = math
                if not .documentThemeColors.isEmpty()
                {
                    applyThemeColors(visual.wnd, .documentThemeColors.toString())
                }

                .blocks.add(visual)
                let geometry = .documentGeometry()
                .placeBlock(.blocks.backPtr(), .blocks.count - 1, geometry.x, geometry.width, ref .contentHeight)
                return
            }

            visual.kind = .Code
        }
        else if block.kind == .Table
        {
            let table = TableView.create(me, .body, block.text.toString())
            visual.wnd   = table
            visual.table = table
            if not .documentThemeColors.isEmpty()
            {
                applyThemeColors(visual.wnd, .documentThemeColors.toString())
            }

            .blocks.add(visual)
            let geometry = .documentGeometry()
            .placeBlock(.blocks.backPtr(), .blocks.count - 1, geometry.x, geometry.width, ref .contentHeight)
            return
        }
        else if block.kind == .Html
        {
            let basePath = .fileName.isEmpty() ? "" : (Path.directoryName(.fileName.toString()) orelse "")
            let prepared = .pendingImageIndex == .pendingIndex ? ref .pendingImages : null
            let html     = HtmlView.createEmbedded(.body, block.text.toString(), basePath, htmlStyle(.documentStyle), prepared)
            html.sigLinkActivated += func|markdown = me|(_, target)
            {
                markdown.sigLinkActivated.call(markdown, target)
            }

            visual.wnd        = html
            visual.html       = html
            visual.searchText = html.document.textContent(0)
            if not .documentThemeColors.isEmpty()
            {
                applyThemeColors(visual.wnd, .documentThemeColors.toString())
                html.setDocumentStyle(htmlStyle(.documentStyle))
            }

            .blocks.add(visual)
            let geometry = .documentGeometry()
            .placeBlock(.blocks.backPtr(), .blocks.count - 1, geometry.x, geometry.width, ref .contentHeight)
            return
        }

        let displayText = block.kind == .Math ? richText(block.text) : blockDisplayText(block.kind, block.text)
        let inline      = InlineView.create(me, .body, displayText.toString(), visual.kind)
        if let highlighter = .fenceHighlighter
        {
            if block.kind == .Code and block.fenceInfo.length
            {
                inline.highlightFence(block.fenceInfo.toString(), highlighter)
            }
        }

        if .pendingImageIndex == .pendingIndex
        {
            inline.images = #move .pendingImages
        }

        inline.images.asynchronous = not .app().deterministicStreaming
        visual.wnd    = inline
        visual.inline = inline
        if not .documentThemeColors.isEmpty()
        {
            applyThemeColors(visual.wnd, .documentThemeColors.toString())
        }

        .blocks.add(visual)

        let geometry = .documentGeometry()
        .placeBlock(.blocks.backPtr(), .blocks.count - 1, geometry.x, geometry.width, ref .contentHeight)
    }

    // Reports whether the document is laid out in slices, from a file or from memory.
    mtd const isStreamed()->bool => .streamsSource or not .fileName.isEmpty()

    // Reports whether an in-memory document is short enough to keep all of its blocks.
    mtd const loadsWholeSource()->bool => .streamsSource and .fileSize <= WholeSourceSize

    mtd needsMore()->bool
    {
        if .pendingIndex >= .pendingBlocks.count and .sourceDone and .sourceCarry.isEmpty()
        {
            return false
        }

        if .blocks.isEmpty()
        {
            return true
        }

        if .loadsWholeSource()
        {
            return true
        }

        if .bytesRead - .residentStart >= ResidentSourceSize and
           not .jumpToEnd and
           not .hasPendingTarget
        {
            return false
        }

        if .jumpToEnd or .hasPendingTarget
        {
            return true
        }

        let viewport = .scroll.paddedClientRect()
        let target   = Math.max(.scroll.scrollPosition().y, .scroll.scrollTarget().y, .waitingScroll ? .waitingScrollTarget.y : 0)
        return target + viewport.height * StreamLookAhead >= .contentHeight
    }

    mtd scheduleMore()
    {
        .retireDistantBlocks()
        if .waitingScroll and
           .retainedBlocks.isEmpty() and
           .bytesRead - .residentStart >= ResidentSourceSize and
           not .blocks.isEmpty()
        {
            .pendingSeek = true
            .pendingSeekPreservesPosition = true
            for block in .blocks where block.wnd.position.bottom() > .scroll.scrollPosition().y
            {
                .pendingSeekOffset = block.sourceOffset
                break
            }

            if .waitingScrollTarget.y > .contentHeight and .virtualHeight > 0
            {
                .pendingSeekOffset = cast(u64, (Math.clamp(.waitingScrollTarget.y / .virtualHeight, 0, 1) * cast(f32, .fileSize)))
                .pendingSeekPreservesPosition = false
                .waitingScroll     = false
            }
        }

        if .loadTimer or (not .pendingSeek and not .needsMore())
        {
            return
        }

        .loadTimer = .addTimer(8_ms)
    }

    // Source bytes do not bound decoded SVG memory. Keep two prefetch reserves behind the
    // reader and release older windows without moving any surviving block or rebuilding it.
    internal mtd retireDistantBlocks()
        where ends .blocks
    {
        if not .fileSize or
           .loadsWholeSource() or
           not .retainedBlocks.isEmpty() or
           .pendingSeek or
           .hasPendingTarget or
           .jumpToEnd or
           (.hasSelection() and not .selectsWhole) or
           .blocks.count < 2
        {
            return
        }

        if .scroll.scrollPosition().y + .scroll.paddedClientRect().height > .contentHeight
        {
            return
        }

        let keepY = .scroll.scrollPosition().y - .scroll.paddedClientRect().height * StreamLookAhead * 2
        var count: u64
        while count + 1 < .blocks.count and .blocks[count + 1].wnd.position.y < keepY
        {
            count += 1
        }

        if not count
        {
            return
        }

        let inlineCount = .blocks[count].orderIndex
        for index in count
        {
            .blocks[index].wnd.destroy()
        }

        .blocks.removeAtOrdered(0, count)
        .inlineOrder.removeAtOrdered(0, inlineCount)
        for inline in .inlineOrder
        {
            inline.orderIndex -= inlineCount
        }

        for ref block in .blocks
        {
            block.orderIndex -= inlineCount
        }

        .searchBlockIndex = .searchBlockIndex >= count and .searchBlockIndex != Swag.U64.Max ? .searchBlockIndex - count : Swag.U64.Max
        .residentStart    = .blocks[0].sourceOffset
        .virtualOrigin    = .blocks[0].wnd.position.y - .documentStyle.topInset
        if .documentStyle.blockMargins.x >= 0 and .documentStyle.blockMargins.y >= 0
        {
            .virtualOrigin -= .blockMargins(.blocks[0].kind).x
        }
    }

    mtd readSource()
    {
        if .sourceDone
        {
            return
        }

        // A block longer than a chunk is searched again for its end after every read. Reading as
        // much as is already carried keeps that work proportional to the block.
        let chunkSize = Math.max(StreamChunkSize, .sourceCarry.length)
        if .streamsSource
        {
            let chunk = .source.chunk(.bytesRead, chunkSize)
            .sourceCarry += chunk
            .bytesRead   += chunk.length
            .sourceDone  = .bytesRead >= .fileSize
            return
        }

        let chunk = catch .stream.readUtf8Chunk(chunkSize) as e
        {
            .reportLoadFailure(Errors.message(e))
            return
        }

        if Utf8.indexOf(chunk.toSlice(), 0_rune) != Swag.U64.Max
        {
            .reportLoadFailure(strings().markdown_NotUtf8)
            return
        }

        if chunk.isEmpty()
        {
            .sourceDone = true
            .stream.close()
            return
        }

        .sourceCarry += chunk
        var positionErrorOutcome: Swag.Error
        var position: #decltype(expect .stream.position())
        catch { position = try .stream.position() } into positionErrorOutcome
        let positionError = positionErrorOutcome.value()
        if positionError == null
        {
            .bytesRead = position
        }
    }

    mtd reportLoadFailure(reason: string)
    {
        .failureReason = reason
        if .failureReason.isEmpty()
        {
            .failureReason = strings().markdown_ReadFailed
        }

        .sigLoadFailed.call(me, .failureReason.toString())
        .sourceCarry = strings().markdown_LoadFailed
        .sourceDone  = true
        .bytesRead   = .fileSize
        .stream.close()
    }

    internal mtd preparePending()->bool
    {
        if .pendingIndex < .pendingBlocks.count
        {
            return true
        }

        .pendingBlocks.clear()
        .pendingIndex      = 0
        .pendingImageIndex = Swag.U64.Max
        var source = takeStreamSource(ref .sourceCarry, .sourceDone, .bytesRead <= .sourceCarry.length)
        if source.isEmpty()
        {
            .readSource()
            source = takeStreamSource(ref .sourceCarry, .sourceDone, .bytesRead <= .sourceCarry.length)
        }

        if source.isEmpty()
        {
            return false
        }

        let sourceSize   = .sourceCarry.length + source.length
        let sourceOffset = .bytesRead >= sourceSize ? .bytesRead - sourceSize : 0
        .pendingBlocks = parseBlocks(source.toString(), frontmatter: sourceOffset == 0)
        for ref block in .pendingBlocks
        {
            block.sourceOffset += sourceOffset
            .source.resolveImages(block)
        }

        return not .pendingBlocks.isEmpty()
    }

    // Read image dimensions on a worker before the next block acquires geometry. Expensive SVG
    // contents remain deferred until paint, where each visible image can show its own spinner.
    internal mtd prepareImages()->bool
    {
        if .pendingImageIndex == .pendingIndex
        {
            return not .imageTask.isPending()
        }

        .pendingImages.clear()
        .pendingImages.basePath     = .fileName.isEmpty() ? "" : (Path.directoryName(.fileName.toString()) orelse "")
        .pendingImages.asynchronous = not .app().deterministicStreaming
        .pendingImageSources.clear()
        .pendingImageIndex = .pendingIndex
        let block = ref .pendingBlocks[.pendingIndex]
        if block.kind == .Html
        {
            var document = HtmlDocument.create()
            var parser: HtmlParser
            parser.start(ref document, .Fragment)
            parser.feed(block.text.toString())
            parser.finish()
            for node, index in document.nodes where node.tag == .Img
            {
                .pendingImageSources.add(String.from(document.attribute(cast(u32, index), "src")))
            }
        }
        else if block.kind != .Table and block.kind != .Math
        {
            let display = blockDisplayText(block.kind, block.text.toString())
            let text    = display.toString()
            var index: u64
            while index < text.count
            {
                let remaining = text[index to]
                if Utf8.startsWith(remaining, "<<")
                {
                    index += 2
                    continue
                }

                let image = parseImageTag(remaining)
                if image.eat
                {
                    var source = String.from(image.source)
                    source.replace("<<", "<")
                    .pendingImageSources.add(#move source)
                    index += image.eat
                }
                else
                {
                    index += 1
                }
            }
        }

        if .pendingImageSources.isEmpty()
        {
            return true
        }

        // The worker owns only the unpublished cache. Window creation, layout, texture upload,
        // and all renderer calls stay on the UI thread; stopLoading joins before retiring it.
        .imageTask.submit(func|view = me|()
        {
            for source in view.pendingImageSources
            {
                discard view.pendingImages.fetch(source.toString())
            }
        })
        if .app().deterministicStreaming
        {
            .imageTask.wait()
        }

        return not .imageTask.isPending()
    }

    internal mtd streamStep()
    {
        defer
        {
            .publishReplacement()
            .resumeWaitingScroll()
        }

        var stopwatch: Time.Stopwatch
        stopwatch.start()
        let visibleWork = .prioritizeViewport or .waitingScroll
        let blockBudget = visibleWork ? SeekBlockBudget : StreamBlockBudget
        let frameBudget = visibleWork ? SeekFrameBudget : StreamFrameBudget
        var blockCount  = 0_u32
        while .needsMore() and blockCount < blockBudget
        {
            if not .preparePending()
            {
                break
            }

            if not .prepareImages()
            {
                break
            }

            .appendBlock(#move .pendingBlocks[.pendingIndex])
            .markPassage(.blocks.count - 1)
            if .pendingHeadingOffset != Swag.U64.Max and .blocks.back().sourceOffset == .pendingHeadingOffset
            {
                .pendingTarget        = .revealTop(.blocks.count - 1)
                .pendingTargetOffset  = Swag.U64.Max
                .pendingHeadingOffset = Swag.U64.Max
            }

            if not .retainedBlocks.isEmpty()
            {
                let appended = .blocks.backPtr()
                appended.wnd.hide()
                if appended.sourceOffset == .replacementAnchorOffset and not .replacementAnchored
                {
                    // Source identity, rather than byte/height ratios, keeps the old block at
                    // precisely the same screen position while the replacement grows around it.
                    let shift = .replacementAnchorY - appended.wnd.position.y
                    for ref block in .blocks
                    {
                        block.wnd.move(block.wnd.position.x, block.wnd.position.y + shift)
                    }

                    .virtualOrigin       += shift
                    .contentHeight       += shift
                    .replacementAnchored = true
                }
            }

            .pendingIndex += 1
            blockCount    += 1
            var target = .replacementAnchored ? .scroll.scrollPosition().y : .pendingTarget
            if .waitingScroll
            {
                target = Math.max(target, .waitingScrollTarget.y)
            }

            if visibleWork and
               not .jumpToEnd and
               .pendingHeadingOffset == Swag.U64.Max and
               (.replacementAnchorOffset == Swag.U64.Max or .replacementAnchored) and
               .contentHeight >= target + .scroll.paddedClientRect().height
            {
                break
            }

            if not .app().deterministicStreaming and stopwatch.elapsedMicroseconds() >= frameBudget
            {
                break
            }
        }

        if .sourceDone and
           .sourceCarry.isEmpty() and
           .pendingIndex >= .pendingBlocks.count and
           .blocks.isEmpty()
        {
            .appendBlock(Block{.Paragraph, strings().markdown_EmptyDocument})
        }

        // Publish one complete batch. Updating the scroll extent for every block repeats resize
        // notifications and exposes intermediate height estimates to an active wheel glide.
        .updateDocumentSize()
        if blockCount
        {
            .invalidate()
        }

        // A byte-estimated target may finish once enough layout surrounds it. A search target may
        // not: its exact rendered occurrence is the completion signal. Stopping on the estimate
        // can leave the requested block just beyond the resident tail, so next/previous appears
        // to stay on the old page.
        let anchorReady = .replacementAnchorOffset == Swag.U64.Max or .replacementAnchored
        if .replacementAnchored
        {
            .pendingTarget = .scroll.scrollPosition().y
        }

        let targetHeight = .scroll.paddedClientRect().height * (.prioritizeViewport ? 1 : 2)
        if anchorReady and
           .hasPendingTarget and
           .pendingSearch.isEmpty() and
           (.pendingHeadingOffset == Swag.U64.Max or not .hasUnloadedSource()) and
           (.pendingTarget + targetHeight <= .contentHeight or not .hasUnloadedSource())
        {
            let keepPosition   = .replacementAnchored
            let animating      = .app().animator.isActive(.scroll.scrollAnimation)
            let animatedTarget = .scroll.scrollTarget()
            .hasPendingTarget    = false
            .pendingTargetOffset = Swag.U64.Max
            .prioritizeViewport  = false

            // Publish the new extent before applying a destination beyond the old scrollbar.
            .publishReplacement()
            let position = .scroll.scrollPosition()
            if not keepPosition
            {
                .repositioning = true
                .scroll.setScrollPos(position.x, .pendingTarget)
                if animating
                {
                    .scroll.smoothScrollTo(animatedTarget)
                }

                .repositioning = false
            }
        }

        if not .pendingSearch.isEmpty() and .findTextOccurrence(.pendingSearch.toString(), .pendingSearchOccurrence)
        {
            .pendingSearch.clear()
            .pendingSearchOccurrence = 0

            // The exact rendered block now owns the destination. Leaving the byte-estimated
            // target alive lets the following streaming turn scroll back to that approximation,
            // producing a correct jump immediately followed by a wrong one.
            .hasPendingTarget    = false
            .pendingTargetOffset = Swag.U64.Max
        }

        if .hasUnloadedSource()
        {
            return
        }

        if .jumpToEnd
        {
            .jumpToEnd = false
            .prioritizeViewport = false
            .publishReplacement()
            let position = .scroll.scrollPosition()
            .repositioning = true
            .scroll.setScrollPos(position.x, .contentHeight)
            .repositioning = false
        }
    }

    // Highlights the passage of the current search in a block that has just been laid out.
    mtd markPassage(index: u64)
    {
        let block = ref .blocks[index]
        if block.sourceOffset == .searchPassage.blockOffset
        {
            discard block.highlightRange(.searchPassage.start, .searchPassage.end)
            .searchBlockIndex = index
        }
    }

    // Returns the scroll position that shows a block from its top, or from its highlighted passage when
    // the viewport cannot hold both.
    mtd revealTop(index: u64)->f32
    {
        let block = ref .blocks[index]
        let top   = block.wnd.position.y - .documentStyle.topInset
        let match = .passageRect(index)
        let room  = .scroll.paddedClientRect().height
        return match.bottom() <= top + room * 0.75 ? top : match.y - room * 0.25
    }

    // Returns where a block shows its highlighted passage, in the coordinates of the scrolled document.
    mtd passageRect(index: u64)->Math.Rectangle
    {
        let block = ref .blocks[index]
        var match: Math.Rectangle
        if .searchPassage.blockOffset != block.sourceOffset or not block.searchMatchRect(ref match)
        {
            return {}
        }

        let origin = block.wnd.surfaceRect()
        match.offset(block.wnd.position.x - origin.x, block.wnd.position.y - origin.y)
        return match
    }

    mtd publishReplacement(force = false)
    {
        if .retainedBlocks.isEmpty() or (not force and (.hasPendingTarget or not .pendingSearch.isEmpty() or .jumpToEnd))
        {
            return
        }

        // An overlapping seek rebuilds the same visible blocks. Keep their decoded images and
        // in-flight jobs so publishing the new window does not make visible figures reload.
        if .replacementAnchorOffset != Swag.U64.Max
        {
            var oldIndex: u64
            for ref block in .blocks
            {
                while oldIndex < .retainedBlocks.count and .retainedBlocks[oldIndex].sourceOffset < block.sourceOffset
                {
                    oldIndex += 1
                }

                if oldIndex >= .retainedBlocks.count or .retainedBlocks[oldIndex].sourceOffset != block.sourceOffset
                {
                    continue
                }

                let old = ref .retainedBlocks[oldIndex]
                if old.kind != block.kind
                {
                    continue
                }

                if block.inline and old.inline
                {
                    block.inline.images.clear()
                    block.inline.images = #move old.inline.images
                }
                else if block.html and old.html
                {
                    block.html.images.clear()
                    block.html.images = #move old.html.images
                }
            }
        }

        for ref block in .retainedBlocks
        {
            block.wnd.destroy()
        }

        .retainedBlocks.clear()
        for ref block in .blocks
        {
            block.wnd.show()
        }

        .replacementAnchorOffset = Swag.U64.Max
        .replacementAnchored     = false
        .repositioning           = true

        // An estimated distant jump can give the first source block a nonzero virtual origin
        // when reverse prefetch finally reaches it. Rebase content and scroll together: the
        // text stays still, and the real beginning remains reachable by the wheel.
        let shift     = .residentStart == 0 ? .virtualOrigin : 0
        let position  = .scroll.scrollPosition()
        let target    = .scroll.scrollTarget()
        let animating = .app().animator.isActive(.scroll.scrollAnimation)
        if shift != 0
        {
            for block in .blocks
            {
                block.wnd.move(block.wnd.position.x, block.wnd.position.y - shift)
            }

            .virtualOrigin         = 0
            .contentHeight         -= shift
            .virtualHeight         = Math.max(.virtualHeight - shift, .contentHeight)
            .pendingTarget         = Math.max(0, .pendingTarget - shift)
            .waitingScrollTarget.y = Math.max(0, .waitingScrollTarget.y - shift)
        }

        .updateDocumentSize()
        if shift != 0
        {
            .scroll.setScrollPos(position.x, position.y - shift)
            if animating
            {
                .scroll.smoothScrollTo(Math.Point{target.x, target.y - shift})
            }
        }

        .repositioning = false
    }

    // If a decoder falls behind despite the prefetch reserve, hold at the last fully covered
    // viewport and resume the requested glide when it is ready. Never paint unloaded space.
    mtd protectVisibleRange(oldPosition, newPosition: Math.Point)
    {
        let viewport = .scroll.paddedClientRect()
        let origin   = .retainedBlocks.isEmpty() ? .virtualOrigin : .retainedOrigin
        let height   = .retainedBlocks.isEmpty() ? .contentHeight : .retainedHeight
        if height - origin < viewport.height and not .hasUnloadedSource()
        {
            return
        }

        let safeY = Math.clamp(newPosition.y, origin, Math.max(origin, height - viewport.height))
        if safeY == newPosition.y
        {
            return
        }

        .waitingScrollTarget   = .scroll.scrollTarget()
        .waitingScrollTarget.y = Math.max(.waitingScrollTarget.y, newPosition.y)
        if newPosition.y < oldPosition.y
        {
            .waitingScrollTarget.y = Math.min(.scroll.scrollTarget().y, newPosition.y)
        }

        .waitingScroll = true
        .repositioning = true
        .scroll.setScrollPos(newPosition.x, safeY)
        .repositioning = false
    }

    mtd resumeWaitingScroll()
    {
        if not .waitingScroll or not .retainedBlocks.isEmpty()
        {
            return
        }

        let viewport = .scroll.paddedClientRect()
        if .waitingScrollTarget.y < .virtualOrigin or (.waitingScrollTarget.y + viewport.height > .contentHeight and .hasUnloadedSource())
        {
            return
        }

        .waitingScroll = false
        .scroll.smoothScrollTo(.waitingScrollTarget)
    }

    mtd stopLoading()
    {
        .prioritizeViewport = false
        .imageTask.wait()
        .pendingImages.clear()
        .pendingImageSources.clear()
        .pendingImageIndex = Swag.U64.Max
        if .loadTimer
        {
            .removeTimer(.loadTimer)
            .loadTimer = null
        }

        .stream.close()
    }

    mtd handleDocumentKey(evt: *KeyEvent)->bool
    {
        if evt.kind != .Pressed
        {
            return false
        }

        // What a read-only document can give the clipboard comes first: the same three keys every
        // other rendered document in the toolkit binds.
        if evt.key == .C and evt.modifiers == .Control
        {
            return .copySelection()
        }

        if evt.key == .A and evt.modifiers == .Control
        {
            .selectAll()
            return true
        }

        if evt.key == .Escape and evt.modifiers == .None and .hasSelection()
        {
            .clearSelection()
            return true
        }

        let position = .scroll.scrollPosition()
        let viewport = .scroll.paddedClientRect()
        let page     = Math.max(viewport.height - .scroll.verticalScrollStep, .scroll.verticalScrollStep)
        var target   = .waitingScroll ? .waitingScrollTarget.y : .hasPendingTarget ? .pendingTarget : .scroll.scrollTarget().y
        switch evt.key
        {
        case .Up where evt.modifiers == .None:                                target -= .scroll.verticalScrollStep
        case .Down where evt.modifiers == .None:                              target += .scroll.verticalScrollStep
        case .PageUp where evt.modifiers == .None:                            target -= page
        case .PageDown where evt.modifiers == .None:                          target += page
        case .Home where evt.modifiers == .None or evt.modifiers == .Control: target = 0
        case .End where evt.modifiers == .None or evt.modifiers == .Control:  target = .scroll.scrollableClientRect().height
        case .Space where evt.modifiers == .None:                             target += page
        case .Space where evt.modifiers == .Shift:                            target -= page
        default: return false
        }

        // The same position notification owns loading, cancellation and viewport protection for
        // keyboard steps, wheel glides and scrollbar gestures.
        .scroll.setScrollPos(position.x, target)
        return true
    }

    // Adds one text view to the reading order and returns the index it took.
    internal mtd registerInline(view: *InlineView)->u64
        where .inlineOrder keeps view
        where ends .inlineOrder
    {
        .inlineOrder.add(view)
        return .inlineOrder.count - 1
    }

    // Repaints every text view between two reading-order positions, inclusive.
    mtd invalidateInlines(one, other: u64)
    {
        if .inlineOrder.isEmpty()
        {
            return
        }

        let first = Math.min(one, other)
        if first >= .inlineOrder.count
        {
            return
        }

        let last = Math.min(Math.max(one, other), .inlineOrder.count - 1)
        for index in first to last
        {
            .inlineOrder[index].invalidateRenderCache()
        }
    }

    // Returns the document position nearest to a surface point.
    //
    // Every text view competes for the point, and the one whose rectangle the pointer is inside —
    // or vertically nearest to — wins, so a drag that leaves the column keeps extending along the
    // block it is beside rather than snapping to the top of the document.
    mtd documentPositionAt(surfacePos: Math.Point)->struct { view: u64, offset: u64, has: bool }
    {
        var result: #returntype
        var best = Swag.F32.Max

        // The element is the view: dereferencing it would copy the window, and a window
        // holds a counted reference on its theme that the copy would release on the way out.
        for view, index in .inlineOrder
        {
            let rect = view.surfaceRect()

            var dx = 0_f32
            if surfacePos.x < rect.x
            {
                dx = rect.x - surfacePos.x
            }
            else if surfacePos.x > rect.right()
            {
                dx = surfacePos.x - rect.right()
            }

            var dy = 0_f32
            if surfacePos.y < rect.y
            {
                dy = rect.y - surfacePos.y
            }
            else if surfacePos.y > rect.bottom()
            {
                dy = surfacePos.y - rect.bottom()
            }

            let score = dy * 4096 + dx
            if score >= best
            {
                continue
            }

            best          = score
            result.view   = index
            result.offset = view.textPositionAt(Math.Point{surfacePos.x - rect.x, surfacePos.y - rect.y}).offset
            result.has    = true
        }

        return result
    }

    mtd applyDocumentStyle()
    {
        let wasRepositioning = .repositioning
        .repositioning = true
        defer .repositioning = wasRepositioning

        // Arrow navigation advances by the same minimum line height used by body text. Page
        // navigation remains viewport-relative in handleDocumentKey.
        .scroll.verticalScrollStep = .documentStyle.bodyLineHeight > 0 ? .documentStyle.bodyLineHeight : .documentFont(.Paragraph, .documentStyle.bodyFontSize).height * .documentStyle.lineHeight
        for ref block in .blocks
        {
            block.releaseRenderCaches()
            if block.inline
            {
                block.inline.layoutWidth = 0
                if block.kind >= .Heading1 and block.kind <= .Heading6
                {
                    block.inline.horizontalAlignment = block.inline.headingAlignment()
                }
                else if block.kind == .Paragraph
                {
                    block.inline.horizontalAlignment = .documentStyle.paragraphAlignment
                }
            }

            if block.table
            {
                block.table.layoutWidth = 0
                for ref cell in block.table.cells
                {
                    cell.view.layoutWidth = 0
                }
            }

            block.html?.setDocumentStyle(htmlStyle(.documentStyle))
        }

        .layoutDocument(preservePosition: true)

        .scheduleMore()
        .invalidate()
    }
}

internal impl View
{
    mtd documentFont(kind: BlockKind, size: u32, style = FontFamilyStyle.Regular)->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let slot = cast(u32, style)
        if kind == .Code or kind == .Metadata
        {
            if let face = .documentStyle.codeTypeFaces[slot]
            {
                return .theme().fonts.createFont(face, size)
            }

            return .theme().createDefaultFontFs(size, style)
        }

        if kind >= .Heading1 and kind <= .Heading6
        {
            if let face = .documentStyle.headingTypeFaces[slot]
            {
                return .theme().fonts.createFont(face, size)
            }
        }

        if let face = .documentStyle.bodyTypeFaces[slot]
        {
            return .theme().fonts.createFont(face, size)
        }

        return .theme().createDefaultFont(size, style)
    }
}

impl View
{
    // Returns where the reading column stands across the view: its left edge and its width.
    //
    // A host places what belongs beside the text, such as a table of contents, in the margins
    // this leaves.
    mtd columnGeometry()->struct {x: f32, width: f32} => .documentGeometry()

    // Returns the share of the document above the bottom of the view, from 0 at the top to 1
    // at the end, as a reading progress shows it. A document that fits the view is at its end.
    //
    // A scroll position is a whole pixel while the extent is not, so a view scrolled as far as it
    // goes can stop half a pixel short of the extent: it is at the end all the same.
    mtd readingProgress()->f32
    {
        let extent   = .scroll.scrollSize.y - .scroll.clientRect().height
        let position = .scroll.scrollPosition().y
        return extent > 0 and extent - position > 0.5 ? Math.clamp(position / extent, 0, 1) : 1
    }

    // Returns the source byte offset of the block nearest the top reading inset.
    //
    // Returns `U64.Max` while no block is laid out. The heading being read is the last one before
    // this offset.
    mtd readingOffset()->u64
    {
        let viewport = .scroll.paddedClientRect()
        let top      = .scroll.localToSurface(Math.Point{0, viewport.y + .documentStyle.topInset}).y
        let visible  = .retainedBlocks.isEmpty() ? .blocks.toSlice() : .retainedBlocks.toSlice()
        var offset   = Swag.U64.Max
        var nearest  = Swag.F32.Max
        for block in visible
        {
            let rect     = block.wnd.surfaceRect()
            let distance = Math.max(rect.y - top, top - rect.bottom(), 0)
            if distance < nearest
            {
                nearest = distance
                offset  = block.sourceOffset
            }
        }

        return offset
    }

    // Creates an empty Markdown document view.
    #[Swag.Discardable]
    func create(contentParent: *Wnd, documentStyle: Style = {})->*View
        where result keeps contentParent
        where result keeps documentStyle
    {
        with let result = Wnd.create!{View}(contentParent, "gui.markdown")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= .NoFocusRing
            .documentStyle   = documentStyle
            .contentHeight   = documentStyle.topInset
        }

        result.scroll = Wnd.create!{ScrollWnd}(result, "", {})
        result.scroll.dockStyle = .Center
        result.scroll.updateFlags(.DisableHorizontal)
        result.scroll.verticalScrollStep       = documentStyle.bodyLineHeight > 0 ? documentStyle.bodyLineHeight : result.documentFont(.Paragraph, documentStyle.bodyFontSize).height * documentStyle.lineHeight
        result.body = result.scroll.createView!{Wnd}()
        result.body.backgroundStyle            = .View
        result.scroll.sigScrollPositionChanged += func|view = result|(_, oldPosition, newPosition)
        {
            view.sigScrolled.call(view)
            view.trimRenderCaches(newPosition.y)
            if (view.jumpToEnd and not view.prioritizeViewport) or view.repositioning
            {
                return
            }

            // Keep an in-flight overlap alive while the wheel moves inside its visible window.
            // A distant scrollbar gesture can still supersede it immediately.
            let viewport = view.scroll.paddedClientRect()

            // Until a direct jump is published, the old resident range cannot clamp a following
            // wheel or key step: that step belongs to the requested destination.
            let directSeek = (view.pendingSeek and not view.pendingSeekPreservesPosition) or (view.prioritizeViewport and view.replacementAnchorOffset == Swag.U64.Max)
            let continuous = not directSeek and
                             (view.wheelScrolling or
                              view.app().animator.isActive(view.scroll.scrollAnimation) or
                              Math.abs(newPosition.y - oldPosition.y) <= viewport.height)
            if continuous
            {
                view.waitingScroll = false
                view.protectVisibleRange(oldPosition, newPosition)
                if not view.retainedBlocks.isEmpty()
                {
                    view.scheduleMore()
                    return
                }
            }
            else
            {
                view.waitingScroll = false
            }

            // A direct scrollbar gesture supersedes a target that is still being materialized.
            // Keeping the old target here lets its next timer pull the reader back after a
            // reversal, which makes resident windows appear to oscillate.
            let supersededTarget = (view.hasPendingTarget or (view.jumpToEnd and view.prioritizeViewport)) and view.pendingSearch.isEmpty()
            if supersededTarget
            {
                view.hasPendingTarget    = false
                view.pendingTargetOffset = Swag.U64.Max
                view.prioritizeViewport  = false
                view.jumpToEnd           = false
            }

            let beforeResident = newPosition.y < view.virtualOrigin
            let approachingResidentStart = view.residentStart and
                                           newPosition.y < oldPosition.y and
                                           newPosition.y < view.virtualOrigin + viewport.height * StreamLookAhead
            let approachingResidentEnd = view.hasUnloadedSource() and
                                         view.bytesRead - view.residentStart >= ResidentSourceSize and
                                         newPosition.y > oldPosition.y and
                                         Math.max(newPosition.y, view.scroll.scrollTarget().y) + viewport.height * StreamLookAhead > view.contentHeight
            let outside = not continuous and (beforeResident or newPosition.y + viewport.height > view.contentHeight)
            if view.virtualHeight > 0 and
               (supersededTarget or not view.blocks.isEmpty()) and
               view.pendingSearch.isEmpty() and
               (approachingResidentStart or approachingResidentEnd or outside)
            {
                let ratio = Math.clamp(newPosition.y / view.scroll.scrollableClientRect().height, 0, 1)
                if not view.pendingSeek and view.retainedBlocks.isEmpty()
                {
                    view.seekPreviousPosition = oldPosition
                }

                view.pendingSeekOffset = cast(u64, (ratio * cast(f32, view.fileSize)))
                view.pendingSeek       = true
                view.pendingSeekPreservesPosition = (continuous or not outside) and (approachingResidentStart or approachingResidentEnd)
                if view.pendingSeekPreservesPosition
                {
                    for block in view.blocks where block.wnd.position.bottom() > view.scroll.scrollPosition().y
                    {
                        view.pendingSeekOffset = block.sourceOffset
                        break
                    }
                }
            }
            else
            {
                view.pendingSeek = false
            }

            view.scheduleMore()
        }

        // The scroll viewport receives its final size during the parent's layout pass. Relayout
        // from that child resize so document centering never uses the previous window width.
        result.scroll.hookOnEvent = func|view = result|(_, evt)
        {
            // Modified wheel gestures belong to the document host, before the viewport scrolls.
            if evt is MouseEvent as mouse where mouse.kind == .Wheel and mouse.modifiers.has(.Control)
            {
                view.processEvent(evt)
                if mouse.accepted
                {
                    return true
                }

                mouse.accepted = true
            }

            if evt is MouseEvent as mouse where mouse.kind == .Wheel and not mouse.modifiers.has(.Shift)
            {
                let position = view.scroll.scrollPosition()
                var target   = view.waitingScroll ? view.waitingScrollTarget : view.scroll.scrollTarget()
                let distance = -mouse.delta.y * view.scroll.verticalScrollStep * 3

                // Reversing the wheel responds immediately instead of first consuming a queued glide.
                if (distance < 0 and target.y > position.y) or (distance > 0 and target.y < position.y)
                {
                    target = position
                }

                target.y += distance
                view.waitingScroll  = false
                view.wheelScrolling = true
                view.scroll.smoothScrollTo(target)
                view.wheelScrolling = false

                // Before the first streamed block, ScrollWnd has no range and clamps the
                // destination to zero without a position notification. Keep that intent until
                // enough content is available; later notches accumulate into the same request.
                if view.hasUnloadedSource() and target.y > view.scroll.scrollTarget().y + 1
                {
                    view.waitingScroll       = true
                    view.waitingScrollTarget = target
                }

                view.scheduleMore()
                return true
            }

            if evt is ResizeEvent as resize
            {
                // ScrollWnd also sends this event when its virtual content size changes.
                // Appending source must not remeasure every resident block, including HTML.
                if resize.oldSize.x != view.scroll.position.width
                {
                    view.resizeDocument()
                }
                else
                {
                    view.updateDocumentSize()
                }

                view.scheduleMore()
            }

            return false
        }

        result.applyLayout()
        result.layoutDocument()
        return result
    }

    // Creates a view and renders the complete Markdown source.
    //
    // `fenceHighlighter` can assign syntax colors to supported code fences. The view keeps
    // the callback for its lifetime. Any context it borrows must live at least as long as the view.
    func createText(contentParent: *Wnd, source: string, documentStyle: Style = {}, fenceHighlighter: maybe FenceHighlighter = null)->*View
        where result keeps contentParent
        where result keeps documentStyle
        where result keeps fenceHighlighter
    {
        let result = View.create(contentParent, documentStyle)
        result.fenceHighlighter = fenceHighlighter
        result.sourceDone       = true
        var parsed = parseBlocks(source)
        for ref block in parsed
        {
            result.appendBlock(#move deref block)
        }

        if result.blocks.isEmpty()
        {
            result.appendBlock(Block{.Paragraph, strings().markdown_EmptyDocument})
        }

        result.updateDocumentSize()
        return result
    }

    // Creates a view and progressively lays out a Markdown document held in memory.
    //
    // Only the blocks around the viewport own windows. The others are estimated from the length
    // of the source, so the cost of opening, scrolling and jumping does not grow with it. A
    // document shorter than 64 KiB is laid out to its end. The view takes the source and answers
    // [[Gui.Markdown.View.revealFileOffset]] and [[Gui.Markdown.View.revealHeading]] at its byte
    // offsets. `fenceHighlighter` follows the same lifetime contract as
    // [[Gui.Markdown.View.createText]].
    func createSource(contentParent: *Wnd, source: #move Source, documentStyle: Style = {}, fenceHighlighter: maybe FenceHighlighter = null)->*View
        where result keeps contentParent
        where result keeps documentStyle
        where result keeps fenceHighlighter
    {
        let result = View.create(contentParent, documentStyle)
        result.fenceHighlighter = fenceHighlighter
        result.source           = #move source
        result.streamsSource    = true
        result.fileSize         = result.source.text.length
        result.sourceDone       = result.fileSize == 0
        result.scheduleMore()
        return result
    }

    // Creates a view and progressively loads a UTF-8 Markdown file.
    //
    // File-open and decoding failures remain visible in the document and are also exposed through
    // [[Gui.Markdown.View.failureReason]] and [[Gui.Markdown.View.sigLoadFailed]].
    // `fenceHighlighter` follows the same lifetime contract as [[Gui.Markdown.View.createText]].
    func createFile(contentParent: *Wnd, fileName: string, documentStyle: Style = {}, fenceHighlighter: maybe FenceHighlighter = null)->*View
        where result keeps contentParent
        where result keeps documentStyle
        where result keeps fenceHighlighter
    {
        let result = View.create(contentParent, documentStyle)
        result.fenceHighlighter = fenceHighlighter
        result.fileName         = fileName
        var openErrorOutcome: Swag.Error
        catch { result.stream = try File.openReadLive(fileName) } into openErrorOutcome
        let openError = openErrorOutcome.value()
        if openError != null
        {
            result.reportLoadFailure(Errors.message(openError))
        }
        else
        {
            var sizeErrorOutcome: Swag.Error
            var size: #decltype(expect result.stream.size())
            catch { size = try result.stream.size() } into sizeErrorOutcome
            let sizeError = sizeErrorOutcome.value()
            if sizeError == null
            {
                result.fileSize = size
            }
            else
            {
                result.reportLoadFailure(Errors.message(sizeError))
            }
        }

        result.scheduleMore()
        return result
    }

    // Replaces the document metrics and optional typefaces while keeping the active colors.
    mtd setDocumentStyle(documentStyle: Style)
    {
        .documentStyle = documentStyle
        .applyDocumentStyle()
    }

    // Applies document-local theme colors to the complete view, including blocks created later.
    //
    // Blocks a streaming file creates afterwards receive the same colors. Pass an empty sheet to
    // resume the application theme.
    mtd setDocumentThemeColors(styleSheetColors: string)
    {
        .documentThemeColors = styleSheetColors
        applyThemeColors(me, styleSheetColors)
        for ref block in .blocks
        {
            block.releaseRenderCaches()
        }

        .invalidate()
    }

    // Reports whether progressive file-loading work is currently scheduled.
    mtd const isLoading()->bool => .loadTimer != null

    // Reports whether file source remains to be read, parsed, or displayed.
    mtd const hasUnloadedSource()->bool => not .sourceDone or not .sourceCarry.isEmpty() or .pendingIndex < .pendingBlocks.count

    // Reports the laid-out height of the source rendered so far.
    mtd const loadedDocumentHeight()->f32 => .contentHeight + .documentStyle.bottomInset

    // Reports whether the reader selected something.
    mtd const hasSelection()->bool => .selectionRange().has

    // Empties the selection.
    mtd clearSelection()
        where ends any Painter
    {
        let range = .selectionRange()
        .selAnchor       = {}
        .selCaret        = {}
        .selecting       = false
        .selectsWhole    = false
        .selectionSource = {}
        .dismissSelectionNotice()
        if range.has
        {
            .invalidateInlines(range.startView, range.endView)
        }
    }

    // Selects the rendered document and reports when the selection covers only loaded text.
    //
    // A document held in memory is selected whole, whatever part of it is laid out. Streaming a
    // file can leave earlier or later source outside the rendered window. The notice gives
    // the source byte range of the selection when the view can determine it.
    mtd selectAll()
    {
        if not .retainedBlocks.isEmpty() or .inlineOrder.isEmpty()
        {
            return
        }

        .selectsWhole    = .streamsSource
        .selAnchor       = {0, 0}
        .selCaret        = SelectionPoint{.inlineOrder.count - 1, .inlineOrder[.inlineOrder.count - 1].textLength}
        .selecting       = false
        .selectionSource = .selectedSourceSpan()
        .invalidateInlines(0, .inlineOrder.count - 1)
        if .selectionSource.limited
        {
            .showSelectionNotice(strings().edit_SelectedLoadedText)
        }
        else
        {
            .dismissSelectionNotice()
        }
    }

    private mtd const hasPartialSource()->bool
    {
        return .isStreamed() and
               not .selectsWhole and
               (.residentStart or
                .hasUnloadedSource() or
                .bytesRead != .fileSize or
                not .failureReason.isEmpty())
    }

    private mtd const selectedSourceSpan()->SelectionSourceSpan
    {
        var result: #returntype
        if not .hasPartialSource() or not .hasSelection()
        {
            return result
        }

        // Capture the bounds now. Subsequent streaming may append views without changing this selection.
        result.limited = true
        if not .failureReason.isEmpty()
        {
            return result
        }

        var started = false
        for ref block, index in .blocks
        {
            var included = block.inline and .selectionInInline(block.inline.orderIndex).has
            if block.table
            {
                for ref cell in block.table.cells where .selectionInInline(cell.view.orderIndex).has
                {
                    included = true
                    break
                }
            }

            if not included
            {
                continue
            }

            if not started
            {
                result.start = block.sourceOffset
                started      = true
            }

            result.end = index + 1 < .blocks.count ? .blocks[index + 1].sourceOffset : .renderedSourceEnd()
        }

        return result
    }

    private mtd dismissSelectionNotice()
    {
        if let toast = .selectionToast where toast.isLocallyVisible()
        {
            toast.dismiss()
        }
    }

    private mtd showSelectionNotice(message: string)
    {
        var detail: String
        if .selectionSource.end > .selectionSource.start
        {
            let first = Format.toString("0x%{X}", .selectionSource.start)
            let last  = Format.toString("0x%{X}", .selectionSource.end - 1)
            detail = Format.toString(strings().markdown_SourceByteRange, first.toString(), last.toString())
        }

        if not .selectionToast
        {
            .selectionToast = Toast.create(me, "Markdown.SelectionScopeNotice")
        }

        .selectionToast.showWrapped(message, detail.toString())
    }

    internal mtd const selectAllLabel()->string => .hasPartialSource() and not .streamsSource ? strings().edit_SelectLoadedText : strings().edit_SelectAll

    internal mtd const copySelectionLabel()->string => .selectionSource.limited ? strings().edit_CopyLoadedText : strings().edit_Copy

    // Returns the selected text, as one line per block and one tab between table cells.
    //
    // Inline formatting resolves to the words it decorated, a formula to its mathematical source,
    // and an embedded page to its text. What comes back is the document as it reads, not the
    // Markdown that produced it.
    mtd selectedText()->String
    {
        if .selectsWhole
        {
            return extractText(.source.text, cellSeparator: "\t")
        }

        var result: #returntype
        let range = .selectionRange()
        if not range.has
        {
            return result
        }

        var started: bool
        for ref block in .blocks
        {
            if block.inline
            {
                let piece = .selectionInInline(block.inline.orderIndex)
                if not piece.has
                {
                    continue
                }

                if started
                {
                    result += "\n"
                }

                result  += block.inline.textSlice(piece.start, piece.end)
                started = true
                continue
            }

            if block.table
            {
                var lastRow = Swag.U32.Max
                for ref cell in block.table.cells
                {
                    let piece = .selectionInInline(cell.view.orderIndex)
                    if not piece.has
                    {
                        continue
                    }

                    if lastRow == Swag.U32.Max
                    {
                        if started
                        {
                            result += "\n"
                        }
                    }
                    else if cell.row != lastRow
                    {
                        result += "\n"
                    }
                    else
                    {
                        result += "\t"
                    }

                    result  += cell.view.textSlice(piece.start, piece.end)
                    lastRow = cell.row
                    started = true
                }

                continue
            }

            // A block with no text view of its own — a formula, an embedded page — is taken whole
            // when the selection runs across it, and left alone when it merely touches an edge.
            if range.startView < block.orderIndex and
               range.endView >= block.orderIndex and
               not block.searchText.isEmpty()
            {
                if started
                {
                    result += "\n"
                }

                result  += block.searchText
                started = true
            }
        }

        return result
    }

    // Puts the selected text on the clipboard, and reports whether there was one.
    //
    // A selection made with Select Loaded Text displays its source range before copying.
    mtd copySelection()->bool
        where ends .children
    {
        if not .hasSelection()
        {
            return false
        }

        if .selectsWhole
        {
            .copyWholeSource()
            return true
        }

        let text = .selectedText()
        if text.isEmpty()
        {
            return false
        }

        if .selectionSource.limited
        {
            .showSelectionNotice(strings().edit_CopyingLoadedText)
        }

        Clipboard.setString(text.toString())
        return true
    }

    // Reads the whole document away from the interface, then fills the clipboard.
    private mtd copyWholeSource()
    {
        if .copyTask.isPending()
        {
            return
        }

        .copyTask.submit(func|view = me|() { view.copiedText = extractText(view.source.text, cellSeparator: "\t") },
                         .taskNotifier(ref .copyTask))
    }

    const CtxCopy      = "Markdown.CtxCopy"          // Command the context menu's copy entry posts.
    const CtxSelectAll = "Markdown.CtxSelectAll"     // Command the context menu's select-all entry posts.

    // Shows the reading context menu at `surfacePos`: copy and select all, with their keyboard shortcuts.
    mtd showContextMenu(surfacePos: Math.Point)
    {
        .setFocus()
        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addItem(.copySelectionLabel(), CtxCopy, shortcut: "Ctrl C", disabled: not .hasSelection())
        menu.addSeparator()
        menu.addItem(.selectAllLabel(), CtxSelectAll, shortcut: "Ctrl A")

        let picked = menu.doModal(surfacePos, .TopLeft, autoDestroy: true) orelse ""
        switch picked
        {
        case CtxCopy:      discard .copySelection()
        case CtxSelectAll: .selectAll()
        }
    }

    // Scrolls to the next rendered match for `text`, wrapping to the first match at the end.
    //
    // Repeating the same query advances within text views. A formula block is one match because
    // it has no text range that can be highlighted separately.
    // Changing the query starts at the first rendered match. A query with no match returns false
    // and clears the current highlight. An empty query leaves the current highlight unchanged.
    // Matching ignores ASCII and Latin-1 letter case.
    mtd findText(text: string)->bool
    {
        if not text.count or .blocks.isEmpty()
        {
            return false
        }

        var matchCount: u64
        for ref block in .blocks
        {
            matchCount += block.searchMatchCount(text)
        }

        if not matchCount
        {
            for ref block in .blocks
            {
                block.clearSearchHighlight()
            }

            .searchBlockIndex = Swag.U64.Max
            .searchQuery.clear()
            .searchMatchOccurrenceInBlock = 0
            return false
        }

        var occurrence = 0_u64
        if Utf8.compare(.searchQuery.toString(), text, .Latin1NoCase) == 0 and
           .searchBlockIndex < .blocks.count
        {
            for index in .searchBlockIndex
            {
                occurrence += .blocks[index].searchMatchCount(text)
            }

            occurrence += .searchMatchOccurrenceInBlock + 1
            if occurrence >= matchCount
            {
                occurrence = 0
            }
        }

        return .findTextOccurrence(text, occurrence)
    }

    // Selects one rendered occurrence in document order. Streaming reveal derives this ordinal
    // from the requested file offset, so repeated words inside the resident context do not all
    // collapse onto its first visible match.
    private mtd findTextOccurrence(text: string, occurrence: u64)->bool
    {
        if not text.count or .blocks.isEmpty()
        {
            return false
        }

        for ref block in .blocks
        {
            block.clearSearchHighlight()
        }

        var remaining = occurrence
        for index in .blocks.count
        {
            let block = ref .blocks[index]
            let count = block.searchMatchCount(text)
            if remaining >= count
            {
                remaining -= count
                continue
            }

            let found = block.highlightText(text, remaining)
            if not found
            {
                return false
            }

            if not .retainedBlocks.isEmpty() and
               .hasUnloadedSource() and
               block.wnd.position.y + .scroll.paddedClientRect().height > .contentHeight
            {
                return false
            }

            .searchBlockIndex = index
            .searchQuery      = text
            .searchMatchOccurrenceInBlock = remaining
            .publishReplacement(true)
            let position = .scroll.scrollPosition()
            .repositioning = true
            .scroll.setScrollPos(position.x, block.wnd.position.y - .documentStyle.topInset)
            .repositioning = false
            return true
        }

        return false
    }

    // Repositions the streamed document at the byte `offset` and reveals `text` once its block is materialized.
    //
    // The preceding bytes are not parsed. Returns whether the reveal was queued.
    mtd revealFileOffset(offset: u64, text: string)->bool => .beginReveal(offset, text)

    // Reveals the rendered occurrence at `offset` in the source.
    //
    // `source` is the original in-memory Markdown text.
    // Markdown syntax and link destinations do not count as rendered matches. The caller supplies
    // that source because an in-memory view does not retain its serialized text.
    mtd revealTextMatch(source: string, offset: u64, text: string)->bool
    {
        if not text.count or offset > source.count
        {
            return false
        }

        let precedingBlocks = parseBlocks(source[0 until offset])
        var occurrence: u64
        for ref block in precedingBlocks
        {
            if block.kind == .Math
            {
                occurrence += textOccurrenceCount(block.text.toString(), text)
            }
            else if block.kind == .Html
            {
                var document = HtmlDocument.create()
                var parser: HtmlParser
                parser.start(ref document, .Fragment)
                parser.feed(block.text.toString())
                parser.finish()
                for node, index in document.nodes where node.kind == .Text
                {
                    occurrence += textOccurrenceCount(document.textOf(cast(u32, index)), text)
                }
            }
            else if block.kind == .Table
            {
                let lines = Tokenize.splitLines(block.text.toString())
                for line, index in lines where index != 1
                {
                    let cells = parseTableCells(line)
                    for ref cell in cells
                    {
                        var inline: InlineView
                        inline.parse(renderInline(cell.toString()).toString())
                        occurrence += inline.searchMatchCount(text)
                    }
                }
            }
            else
            {
                var inline: InlineView
                inline.parse(block.text.toString())
                occurrence += inline.searchMatchCount(text)
            }
        }

        return .findTextOccurrence(text, occurrence)
    }

    // Returns the file or folder a link of this document names, whether it exists or not.
    //
    // The result is empty for a fragment of the document itself, for a web address, and for
    // in-memory content. Resolve a fragment with [[Gui.Markdown.headingOffset]].
    mtd const localLinkFile(url: string)->String => htmlLocalLinkPath(Path.directoryName(.fileName.toString()) orelse "", url)

    // Brings the heading at a source byte offset to the top reading inset without a search mark.
    //
    // Use offsets from [[Gui.Markdown.parseHeadings]]. A distant file-backed heading starts its
    // own viewport, without laying out preceding blocks. Text is prepared for the next paint;
    // images may finish asynchronously. True means the destination was shown or queued.
    // In-memory views return false if the offset does not identify a heading.
    mtd revealHeading(offset: u64)->bool => .revealExact(offset, headingOnly: true)

    // Brings the block that starts at a source byte offset to the top reading inset without a search mark.
    //
    // Use an offset [[Gui.Markdown.View.readingOffset]] returned for the same unchanged source,
    // to return to a place the reader left. A distant block of a streamed document starts its own viewport
    // as a heading does in [[Gui.Markdown.View.revealHeading]]. True means the destination was
    // shown or queued; in-memory views return false if no laid-out block starts at the offset.
    mtd revealBlock(offset: u64)->bool => .revealExact(offset, headingOnly: false)

    // Highlights a passage of [[Gui.Markdown.readText]] and scrolls to it.
    //
    // `blockOffset` is the source offset of the block that holds it. `start` and `length` count bytes
    // from the start of that block's text. A distant passage of a streamed document is shown once its
    // block is laid out, and a formula is shown without a highlight. Returns false when the offset is
    // outside the document. [[Gui.Markdown.View.clearSearchHighlight]] removes the mark.
    mtd revealText(blockOffset, start, length: u64)->bool => .revealExact(blockOffset, headingOnly: false, passage: {blockOffset, start, start + length})

    // Returns the source of a document held in memory, or an empty string.
    //
    // The text belongs to the view and does not change while the view lives, so a worker may read it
    // with [[Gui.Markdown.readText]] until then.
    mtd const sourceText()->string => .source.text.toString()

    private mtd revealExact(offset: u64, headingOnly: bool, passage: SearchPassage = {})->bool
    {
        .clearSearchHighlight()
        .searchPassage = passage
        .waitingScroll = false
        .jumpToEnd     = false

        // A click supersedes the wheel's animation as well as its deferred loading request.
        .scroll.setScrollPos(.scroll.scrollPosition())
        for block, index in .blocks where .retainedBlocks.isEmpty() and
                                          block.sourceOffset == offset and
                                          (not headingOnly or (block.kind >= .Heading1 and block.kind <= .Heading6))
        {
            .markPassage(index)
            let match    = .passageRect(index)
            let position = .scroll.scrollPosition()
            let room     = .scroll.paddedClientRect().height
            if not match.isEmpty() and match.y >= position.y and match.bottom() <= position.y + room
            {
                // Stepping through the matches on screen leaves the page still.
                return true
            }

            let top = .revealTop(index)
            if .hasUnloadedSource() and top + room > .contentHeight
            {
                break
            }

            // Only travel through nearby, fully laid-out text. A streamed seek needs
            // the exact location immediately so its loader can replace the right blocks.
            if not .isStreamed() and Math.abs(top - position.y) <= room
            {
                .scroll.smoothScrollTo({position.x, top})
            }
            else
            {
                .repositioning = true
                .scroll.setScrollPos(position.x, top)
                .repositioning = false
            }

            .scheduleMore()
            return true
        }

        if not .isStreamed() or offset >= .fileSize
        {
            return false
        }

        .seekPreviousPosition = .scroll.scrollPosition()
        let queued = .beginReveal(offset, "", exactHeading: true)
        if queued
        {
            .streamStep()
            .scheduleMore()
        }

        return queued
    }

    private mtd beginReveal(offset: u64, text: string, preservePosition = false, viewportFirst = false, exactHeading = false)->bool
    {
        let requestedPosition = .scroll.scrollPosition()
        let wasRepositioning  = .repositioning
        .repositioning = true
        defer .repositioning = wasRepositioning
        .stopLoading()
        .prioritizeViewport = viewportFirst or preservePosition or exactHeading

        // Only an overlapping prefetch belongs to the held gesture. A search or explicit
        // jump owns a new destination and must not resume the wheel's older request.
        if not preservePosition
        {
            .waitingScroll = false
        }

        .pendingSeek          = false
        .pendingSeekOffset    = 0
        .pendingHeadingOffset = Swag.U64.Max

        // The positions a selection is expressed in name views that are about to be destroyed,
        // and the document they addressed is being rebuilt from another offset of the file.
        .selAnchor       = {}
        .selCaret        = {}
        .selecting       = false
        .selectionSource = {}
        .dismissSelectionNotice()
        .inlineOrder.clear()

        if .retainedBlocks.isEmpty()
        {
            .retainedBlocks = #move .blocks
            .retainedOrigin = .virtualOrigin
            .retainedHeight = .contentHeight
        }
        else
        {
            for ref block in .blocks
            {
                block.wnd.destroy()
            }

            .blocks.clear()
        }

        .replacementAnchorOffset = Swag.U64.Max
        .replacementAnchored     = false
        if preservePosition
        {
            let position = .scroll.scrollPosition().y
            for block in .retainedBlocks where block.wnd.position.bottom() > position
            {
                .replacementAnchorOffset = block.sourceOffset
                .replacementAnchorY      = block.wnd.position.y
                break
            }
        }

        .pendingBlocks.clear()
        .pendingIndex = 0
        .sourceCarry.clear()
        .sourceDone       = false
        .searchBlockIndex = Swag.U64.Max
        .searchQuery.clear()
        .searchMatchOccurrenceInBlock = 0
        .pendingSearch = text
        .pendingSearchOccurrence      = 0

        let requested = Math.min(offset, .fileSize)

        // Outline offsets already identify a complete block and a UTF-8 boundary. Reading from
        // that boundary makes the work depend on the viewport, not on the preceding section.
        let viewportBytes = cast(u64, Math.ceil(.scroll.paddedClientRect().height * cast(f32, .fileSize) / Math.max(.virtualHeight, 1)))
        let tailContext   = Math.min(Math.max(viewportBytes * 4, 4096_u64), RevealContextSize)
        let headingTail   = exactHeading and .fileSize - requested <= tailContext
        let start         = headingTail ? requested - Math.min(requested, tailContext) :
                            exactHeading ? requested : requested > RevealContextSize ? requested - RevealContextSize : 0
        let revealTail = viewportFirst and .fileSize - requested <= viewportBytes * 2
        if revealTail
        {
            .jumpToEnd = true
        }

        for adjustment in 4_u32
        {
            let actual    = Math.min(start + adjustment, .fileSize)
            let chunkSize = exactHeading and not headingTail ? StreamChunkSize : RevealChunkSize
            var chunk: String
            if .streamsSource
            {
                if actual < .fileSize and (.source.text[actual] & 0xC0) == 0x80
                {
                    continue
                }

                chunk = .source.chunk(actual, chunkSize)
            }
            else
            {
                .stream = catch File.openReadLive(.fileName.toString()) { return false }
                discard catch .stream.seek(.Begin, actual)
                chunk = catch .stream.readUtf8Chunk(chunkSize)
                {
                    .stream.close()
                    continue
                }
            }

            let localTarget = requested > actual ? Math.min(requested - actual, chunk.length) : 0

            // A direct jump starts at its block. Overlapping prefetch retains leading context
            // so reverse scrolling can continue through the previous resident boundary.
            var boundary: u64
            if headingTail
            {
                // Leave enough source before a short final section to cover the viewport above it.
                let reserve  = tailContext * 3 / 4
                let probeEnd = localTarget > reserve ? localTarget - reserve : 0
                boundary = streamBoundary(chunk.toString()[0 until probeEnd], actual == 0)

                // Before the first paint, the byte/height estimate can still describe only an
                // empty viewport. Bound the leading context by blocks too, leaving half the
                // seek budget for the heading and the content that follows it.
                let preceding = parseBlocks(chunk.toString()[0 until localTarget], frontmatter: actual == 0)
                if preceding.count > SeekBlockBudget / 2
                {
                    boundary = Math.max(boundary, preceding[preceding.count - SeekBlockBudget / 2].sourceOffset)
                }
            }
            else if viewportFirst
            {
                // Locate a complete block without laying out its offscreen predecessors.
                // At EOF retain enough preceding source to fill the final viewport as well.
                let tailContext = revealTail ? Math.max(viewportBytes * 2, 1024_u64) : 0
                let probeEnd    = localTarget > tailContext ? localTarget - tailContext : 0
                boundary = streamBoundary(chunk.toString()[0 until probeEnd], actual == 0)
            }
            else if not exactHeading and (actual or preservePosition)
            {
                // Overlap only a few screens when continuing a gesture. Parsing a fixed 32 KiB
                // prefix can take hundreds of blocks before the wheel's first line is ready.
                let context = preservePosition ? Math.min(ReverseContextSize, Math.max(viewportBytes * 2, 1024_u64)) : ReverseContextSize

                // Reaching byte zero in the read buffer does not require rendering its whole
                // prefix. Keep zero only when it falls inside the useful reverse reserve.
                if actual or localTarget > context
                {
                    let probeEnd = localTarget > context ? localTarget - context : Math.min(localTarget, StreamChunkSize)
                    boundary = streamBoundary(chunk.toString()[0 until probeEnd], actual == 0)
                    if not boundary and localTarget > probeEnd
                    {
                        boundary = streamBoundary(chunk.toString()[0 until localTarget], actual == 0)
                    }
                }
            }

            let previousHeight = Math.max(.virtualHeight, .scroll.scrollableClientRect().height)
            .residentStart = actual + boundary
            .bytesRead     = actual + chunk.length
            .sourceCarry   = String.from(chunk.toString()[boundary to])
            let targetInResident = requested - .residentStart
            var searchFrom: u64
            while text.count > 0
            {
                let match = Utf8.indexOf(.sourceCarry.toString(), text, searchFrom, .Latin1NoCase)
                if match == Swag.U64.Max or match >= targetInResident
                {
                    break
                }

                .pendingSearchOccurrence += 1
                searchFrom = match + Math.max(text.count, 1)
            }

            .sourceDone           = .bytesRead >= .fileSize
            .virtualHeight        = Math.max(previousHeight, .scroll.paddedClientRect().height)
            .virtualOrigin        = .fileSize ? .virtualHeight * cast(f32, .residentStart) / cast(f32, .fileSize) : 0
            .contentHeight        = .virtualOrigin + .documentStyle.topInset
            .pendingTarget        = .fileSize ? .virtualHeight * cast(f32, requested) / cast(f32, .fileSize) : 0
            .hasPendingTarget     = not .jumpToEnd
            .pendingTargetOffset  = .hasPendingTarget and not preservePosition and not exactHeading ? requested : Swag.U64.Max
            .pendingHeadingOffset = exactHeading ? requested : Swag.U64.Max
            if viewportFirst
            {
                // The thumb already chose a document coordinate. Anchor the requested block
                // there instead of chasing a changing byte/height estimate during preparation.
                .pendingTarget       = requestedPosition.y
                .pendingTargetOffset = Swag.U64.Max
                .virtualOrigin       = .pendingTarget
                .contentHeight       = .virtualOrigin + .documentStyle.topInset
            }

            .layoutDocument()

            // A text reveal has an exact rendered destination. Keep the current position until
            // that occurrence exists instead of exposing the byte-based loading estimate first.
            if .retainedBlocks.isEmpty() and not .jumpToEnd and .pendingSearch.isEmpty()
            {
                .scroll.setScrollPos(0, .virtualOrigin)
            }

            .scheduleMore()
            return true
        }

        return false
    }

    // Removes a programmatic search mark and cancels any unfinished reveal destination.
    mtd clearSearchHighlight()
    {
        .pendingHeadingOffset = Swag.U64.Max
        .searchPassage        = {}
        .pendingSearch.clear()
        .pendingSearchOccurrence = 0
        .hasPendingTarget        = false
        .pendingTargetOffset     = Swag.U64.Max
        .prioritizeViewport      = false
        .pendingSeek             = false
        .pendingSeekOffset       = 0
        .searchBlockIndex        = Swag.U64.Max
        .searchQuery.clear()
        .searchMatchOccurrenceInBlock = 0
        for ref block in .blocks
        {
            block.clearSearchHighlight()
        }
    }

    // Reports the current search highlight in surface coordinates.
    //
    // Returns false while a streamed occurrence has not produced its visual block yet. The host
    // owns presentation and may poll after [[Gui.Markdown.View.revealFileOffset]].
    mtd searchMatchRect(result: *Math.Rectangle)->bool
    {
        // The blocks of a passage still being prepared are not on screen yet.
        let preparing = .searchPassage.blockOffset != Swag.U64.Max and not .retainedBlocks.isEmpty()
        return .searchBlockIndex < .blocks.count and
               not preparing and
               .blocks[.searchBlockIndex].searchMatchRect(result)
    }
}

// What the pointer gesture drives, and what a text view paints its own selection from.
//
// A selection spans windows, so the document owns both ends of it while each text view owns
// the glyphs: these are the two halves talking to each other, not a surface a consumer uses.
internal impl View
{
    // Reports whether a selection drag is in flight.
    mtd const isSelecting()->bool => .selecting

    // Starts a selection drag at one position of one text view.
    mtd beginSelection(view: *InlineView, offset: u64)
        where ends any Painter
    {
        // Retained windows still paint, but their reading-order indices belong to the old
        // document. Do not let a click address an unrelated, unpublished replacement inline.
        if not .retainedBlocks.isEmpty()
        {
            return
        }

        .setFocus()
        .clearSelection()
        .selAnchor = SelectionPoint{view.orderIndex, offset}
        .selCaret  = .selAnchor
        .selecting = true
    }

    // Moves the free end of the drag to the document position under a surface point.
    mtd extendSelection(surfacePos: Math.Point)
    {
        if not .selecting
        {
            return
        }

        let hit = .documentPositionAt(surfacePos)
        if not hit.has or (hit.view == .selCaret.view and hit.offset == .selCaret.offset)
        {
            return
        }

        // Both the range the caret left and the range it now covers have to be repainted, so the
        // union of where it was, where it is, and the anchor is what the drag touches.
        let previous = .selCaret
        .selCaret = SelectionPoint{hit.view, hit.offset}
        let low  = Math.min(previous.view, hit.view, .selAnchor.view)
        let high = Math.max(previous.view, hit.view, .selAnchor.view)
        .invalidateInlines(low, high)
    }

    // Ends a selection drag, keeping what it selected.
    mtd endSelection()
    {
        .selecting = false
    }

    // Selects the word around one position, the double-click gesture.
    mtd selectWordAt(view: *InlineView, offset: u64)
        where ends any Painter
    {
        if not .retainedBlocks.isEmpty()
        {
            return
        }

        .setFocus()
        .clearSelection()
        let word = view.wordRangeAt(offset)
        .selAnchor = SelectionPoint{view.orderIndex, word.start}
        .selCaret  = SelectionPoint{view.orderIndex, word.end}
        .selecting = false
        view.invalidateRenderCache()
    }

    // Returns the selection normalized to reading order, with `has` false when it is empty.
    mtd const selectionRange()->struct { startView: u64, startOffset: u64, endView: u64, endOffset: u64, has: bool }
    {
        var result: #returntype
        if .selectsWhole
        {
            result.has = not .inlineOrder.isEmpty()
            if result.has
            {
                result.endView   = .inlineOrder.count - 1
                result.endOffset = .inlineOrder[result.endView].textLength
            }

            return result
        }

        if .selAnchor.view == Swag.U64.Max or .selCaret.view == Swag.U64.Max
        {
            return result
        }

        if .selAnchor.view == .selCaret.view and .selAnchor.offset == .selCaret.offset
        {
            return result
        }

        let anchorFirst = .selAnchor.view < .selCaret.view or (.selAnchor.view == .selCaret.view and .selAnchor.offset < .selCaret.offset)
        result.startView   = anchorFirst ? .selAnchor.view : .selCaret.view
        result.startOffset = anchorFirst ? .selAnchor.offset : .selCaret.offset
        result.endView     = anchorFirst ? .selCaret.view : .selAnchor.view
        result.endOffset   = anchorFirst ? .selCaret.offset : .selAnchor.offset
        result.has         = true
        return result
    }

    // Returns the part of the selection falling inside one text view, in that view's own text
    // coordinates. This is what a view paints its selection from.
    mtd const selectionInInline(orderIndex: u64)->struct { start: u64, end: u64, has: bool }
    {
        var result: #returntype
        let range = .selectionRange()
        if not range.has or orderIndex < range.startView or orderIndex > range.endView
        {
            return result
        }

        result.start = orderIndex == range.startView ? range.startOffset : 0
        result.end   = orderIndex == range.endView ? range.endOffset : .inlineOrder[orderIndex].textLength
        result.has   = result.end > result.start
        return result
    }
}

internal impl IWnd for View
{
    mtd impl onPaint(_: *PaintEvent)
    {
        if .pendingSeek
        {
            let offset = .pendingSeekOffset
            let preservePosition = .pendingSeekPreservesPosition
            discard .beginReveal(offset, "", preservePosition, viewportFirst: not preservePosition)
        }

        if not .prioritizeViewport and not .waitingScroll
        {
            return
        }

        .streamStep()
        if (.hasPendingTarget or .jumpToEnd) and
           .replacementAnchorOffset == Swag.U64.Max and
           not .retainedBlocks.isEmpty()
        {
            // Slow image decoding may outlive this frame. Keep the previous reading surface
            // intact until the complete destination can replace it.
            .repositioning = true
            .scroll.setScrollPos(.seekPreviousPosition.x, .seekPreviousPosition.y)
            .repositioning = false
        }

        .scheduleMore()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            var changed = false
            for ref block in .blocks where block.kind >= .AlertNote and block.kind <= .AlertCaution
            {
                if not changed
                {
                    .clearSelection()
                }

                let displayText = blockDisplayText(block.kind, block.searchText.toString())
                block.inline!.clearSearchHighlight()
                block.inline.parse(displayText.toString())
                block.inline.invalidateRenderCache()
                changed = true
            }

            if changed
            {
                .searchBlockIndex = Swag.U64.Max
                .layoutDocument()
            }
        }

        evt.accepted = false
    }

    mtd impl onThemeEvent(_: *ThemeEvent)
    {
        if .scroll != null
        {
            .applyDocumentStyle()
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if not .handleDocumentKey(evt)
        {
            evt.accepted = false
        }
    }

    // The ground between and around the blocks answers for the document as a whole: a press on it
    // drops the selection the way every document viewer reads, and the menu is the same one a
    // block offers.
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        switch evt.kind
        {
        case .Pressed where evt.button == .Left:
            .setFocus()
            .clearSelection()

        case .Pressed where evt.button == .Right:
            .showContextMenu(evt.surfacePos)

        default:
            evt.accepted = false
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopLoading()
        .copyTask.wait()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        evt.accepted = evt.task == ref .copyTask
        if evt.accepted and .copyTask.isDone()
        {
            Clipboard.setString(.copiedText.toString())
            .copiedText = {}
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .loadTimer
        {
            evt.accepted = false
            return
        }

        .removeTimer(evt.timer)
        .loadTimer = null
        if .pendingSeek
        {
            let offset = .pendingSeekOffset
            let preservePosition = .pendingSeekPreservesPosition
            .pendingSeek = false
            discard .beginReveal(offset, "", preservePosition, viewportFirst: not preservePosition)
            if not preservePosition
            {
                .streamStep()
            }

            return
        }

        .streamStep()
        .scheduleMore()
    }
}
