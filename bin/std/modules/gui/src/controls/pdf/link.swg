#global #[Swag.Proven(.BoundCheck)]
#global public
#global namespace Pdf

using Core

// Identifies the target carried by a page link.
enum LinkTargetKind
{
    Unsupported     // The link has no usable URI or local page destination.
    Uri             // A URI reference.
    Page            // A destination in this document.
}

// A passive link annotation in displayed page coordinates, measured in PDF points.
struct PageLink
{
    public
    {
        bounds:    Math.Rectangle     // The rectangle that contains the link, from the page top-left.
        kind:      LinkTargetKind     // Which destination fields are populated.
        uri:       String             // For Uri targets, the owned URI reference. It can be relative to the document URI base.
        pageIndex: u64                // For Page targets, the zero-based destination page index.
        position:  Math.Point         // For Page targets, the destination position from that page's top-left.
    }

    internal
    {
        flags: u32     // Source annotation flags, including visibility and print restrictions.
    }
}

internal func validLinkBounds(rect: Math.Rectangle)->bool
{
    return rect.width > 0 and
           rect.height > 0 and
           Math.isFinite(rect.x) and
           Math.isFinite(rect.y) and
           Math.isFinite(rect.right()) and
           Math.isFinite(rect.bottom())
}

internal func readUriBase(parser: *PdfParser)->String
{
    return String.from(parser.stringValue(parser.dict(parser.dict(parser.catalogId, "URI"), "Base")))
}

internal func decodePageLinks(parser: *PdfParser, pageId: u32, region: PageRegion, sources: [..] const PageSource, destinations: *DestinationResolver)->Array!{PageLink}
{
    var result: #returntype
    let annotations = parser.dict(pageId, "Annots")
    if annotations == InvalidNode or parser.nodes[annotations].kind != .Array
    {
        return result
    }

    let values = parser.nodes[annotations].values
    for node in values where parser.name(parser.dict(node, "Subtype")) == "Link"
    {
        let rectId = parser.dict(node, "Rect")
        if rectId == InvalidNode or
           parser.nodes[rectId].kind != .Array or
           parser.nodes[rectId].values.count < 4
        {
            continue
        }

        let rect  = parser.nodes[rectId].values
        let first = Math.Point{cast(f32, parser.number(rect[0], Swag.F64.NaN)), cast(f32, parser.number(rect[1], Swag.F64.NaN))}
        let last  = Math.Point{cast(f32, parser.number(rect[2], Swag.F64.NaN)), cast(f32, parser.number(rect[3], Swag.F64.NaN))}
        if not Math.isFinite(first.x) or
           not Math.isFinite(first.y) or
           not Math.isFinite(last.x) or
           not Math.isFinite(last.y)
        {
            continue
        }

        var link: PageLink
        link.bounds.set(displayedPagePoint(first, region), displayedPagePoint(last, region))
        if not validLinkBounds(link.bounds)
        {
            continue
        }

        let flags = parser.integer(parser.dict(node, "F"))
        if flags >= 0 and flags <= Swag.U32.Max
        {
            link.flags = cast(u32, flags)
        }

        let action = parser.dict(node, "A")
        let kind   = parser.name(parser.dict(action, "S"))
        var dest   = parser.dict(node, "Dest")
        if dest == InvalidNode and kind == "GoTo"
        {
            dest = parser.dict(action, "D")
        }

        if dest != InvalidNode
        {
            let target = destinations.resolve(parser, sources, dest)
            if target.pageIndex != Swag.U64.Max
            {
                link.kind      = .Page
                link.pageIndex = target.pageIndex
                link.position  = target.position
            }
        }
        else if kind == "URI" and not parser.boolean(parser.dict(action, "IsMap"))
        {
            let uri = parser.stringValue(parser.dict(action, "URI"))
            if uri.count
            {
                link.kind = .Uri
                link.uri  = uri
            }
        }

        result.add(#move link)
    }

    return result
}
