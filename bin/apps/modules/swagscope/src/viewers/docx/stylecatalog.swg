#global internal
#global namespace Viewers.Docx

using Core

enum StyleKind
{
    Other
    Paragraph
    Character
    Table
}

struct ResolvedStyle
{
    run:       RunFormat
    paragraph: ParagraphFormat
    table:     TablePaint
    limited:   bool
}

private struct DocumentStyle
{
    id:        String
    parent:    String
    kind:      StyleKind
    run:       RunFormat
    paragraph: ParagraphFormat
    table:     TablePaint
    resolved:  ResolvedStyle
}

// Named Word styles are resolved once; callers never walk untrusted inheritance chains.
struct StyleCatalog
{
    private styles:     Array!{DocumentStyle}
    private index:      HashTable!{String, u64}
    defaultParagraphId: String
    defaultTableId:     String
    defaultRun:         RunFormat
    defaultParagraph:   ParagraphFormat
    loaded:             bool
}

impl StyleCatalog
{
    func parse(source: string, theme: *const Package.OfficeTheme)->StyleCatalog fail
    {
        var result: #returntype
        result.loaded = source.count != 0
        var scan               = Package.Scanner.create(source)
        var token:           Package.Token
        var current:         DocumentStyle
        var inStyle            = false
        var inDefaults         = false
        var inRun              = false
        var inParagraph        = false
        var tablePaint:      TablePaintReader
        var inTableProperties  = false
        var inConditionalTable = false
        var inBandCells        = false
        var conditionalBand: TableRowBand
        var styleCount         = 0_u64
        var isDefault          = false
        var sawRoot            = false
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if not sawRoot
                {
                    if not token.isElement("styles")
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    sawRoot = true
                }

                if token.isElement("docDefaults")
                {
                    inDefaults = not token.empty
                }
                else if token.isElement("style")
                {
                    if inStyle
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    styleCount += 1
                    if styleCount > 4096
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }

                    current    = {}
                    tablePaint = {}
                    current.id = token.attribute("styleId") orelse ""
                    if current.id.count > 256
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }

                    let kind = token.attribute("type") orelse ""
                    switch kind
                    {
                    case "paragraph": current.kind = .Paragraph
                    case "character": current.kind = .Character
                    case "table":     current.kind = .Table
                    }

                    isDefault = token.attribute("default") == "1" or token.attribute("default") == "true"
                    inStyle   = true
                }
                else if inStyle and token.isElement("basedOn")
                {
                    current.parent = token.attribute("val") orelse ""
                    if current.parent.count > 256
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
                else if inStyle and current.kind == .Table
                {
                    if token.isElement("tblStylePr")
                    {
                        inConditionalTable       = not token.empty
                        tablePaint.paint.limited = true
                        switch token.attribute("type") orelse ""
                        {
                        case "band1Horz": conditionalBand = .Odd
                        case "band2Horz": conditionalBand = .Even
                        default: conditionalBand = .None
                        }
                    }
                    else if inConditionalTable and conditionalBand != .None
                    {
                        if token.isElement("tcPr")
                        {
                            inBandCells = not token.empty
                        }
                        else if inBandCells and token.isElement("shd")
                        {
                            let fill = readTableFill(ref token)
                            tablePaint.paint.bandFills[cast(u64, conditionalBand)] = fill.color
                        }
                    }
                    else if not inConditionalTable
                    {
                        if token.isElement("tblPr")
                        {
                            inTableProperties = not token.empty
                        }
                        else if inTableProperties
                        {
                            discard tablePaint.start(ref token, "tblBorders")
                        }
                    }
                }
                else if (inStyle or inDefaults) and token.isElement("pPr")
                {
                    inParagraph = not token.empty
                }
                else if (inStyle or inDefaults) and not inParagraph and token.isElement("rPr")
                {
                    inRun = not token.empty
                }
                else if inRun
                {
                    if inStyle
                    {
                        current.run.read(ref token, theme)
                    }
                    else
                    {
                        result.defaultRun.read(ref token, theme)
                    }
                }
                else if inParagraph
                {
                    if inStyle
                    {
                        current.paragraph.read(ref token)
                    }
                    else
                    {
                        result.defaultParagraph.read(ref token)
                    }
                }
            }

            if (token.kind == .End or token.empty) and token.isElement("style") and inStyle
            {
                if not current.id.isEmpty() and current.kind != .Other
                {
                    if result.index.tryFind(current.id)
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    if isDefault and current.kind == .Paragraph
                    {
                        result.defaultParagraphId = current.id
                    }

                    if isDefault and current.kind == .Table
                    {
                        result.defaultTableId = current.id
                    }

                    current.table = #move tablePaint.paint
                    result.index.add(current.id, result.styles.count)
                    result.styles.add(#move current)
                }

                inStyle            = false
                inRun              = false
                inParagraph        = false
                inTableProperties  = false
                inConditionalTable = false
                inBandCells        = false
            }

            if token.kind == .End
            {
                if token.isElement("docDefaults")
                {
                    inDefaults = false
                }
                else if token.isElement("tblStylePr")
                {
                    inConditionalTable = false
                    inBandCells        = false
                }
                else if token.isElement("tcPr")
                {
                    inBandCells = false
                }
                else if token.isElement("tblPr") and not inConditionalTable
                {
                    inTableProperties = false
                }
                else if inTableProperties and not inConditionalTable and token.isElement("tblBorders")
                {
                    tablePaint.end(ref token, "tblBorders")
                }
                else if token.isElement("rPr")
                {
                    inRun = false
                }
                else if token.isElement("pPr")
                {
                    inParagraph = false
                }
            }
        }

        if scan.damaged or inStyle or (result.loaded and not sawRoot)
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if result.defaultParagraphId.isEmpty() and result.index.tryFind(String.from("Normal"))
        {
            result.defaultParagraphId = "Normal"
        }

        for index in result.styles.count
        {
            let resolved = result.resolve(index)
            result.styles[index].resolved = resolved
        }

        return result
    }

    private mtd const resolve(index: u64)->ResolvedStyle
    {
        var result: #returntype
        var chain:  Array!{u64}
        var current = index
        while true
        {
            var repeated = false
            for previous in chain where previous == current
            {
                repeated = true
            }

            if repeated or chain.count >= 64
            {
                result.limited = true
                break
            }

            chain.add(current)
            let style = ref .styles[current]
            if style.parent.isEmpty()
            {
                break
            }

            let parent = .index.tryFind(style.parent)
            if not parent or .styles[parent.value].kind != style.kind
            {
                result.limited = true
                break
            }

            current = parent.value
        }

        for offset in chain.count
        {
            let style = ref .styles[chain[chain.count - 1 - offset]]
            result.run.applyStyle(ref style.run)
            result.paragraph.overlay(ref style.paragraph)
            result.table.overlay(ref style.table)
        }

        return result
    }

    mtd const lookup(id: String, kind: StyleKind)->maybe *const ResolvedStyle
    {
        let item = .index.tryFind(id)
        if not item or .styles[item.value].kind != kind
        {
            return null
        }

        return ref .styles[item.value].resolved
    }
}
