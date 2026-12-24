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

// Names the kind of page content a decoder could not represent.
enum PageOmissionKind
{
    Image           // An image XObject that could not be decoded.
    InlineImage     // An inline image that could not be decoded.
    Form            // A form XObject whose content could not be read.
    Font            // A font resource that could not be loaded or used as authored.
    Content         // A malformed or unsupported operation or stretch of the page content stream.
    Annotation      // An annotation appearance that could not be painted.
    Shading         // A gradient or mesh that could not be painted.
    Pattern         // A repeating or shaded paint that could not be applied.
    SoftMask        // Transparency coverage that could not be applied.
    TextClip        // A clip from text outlines that could not be built.
}

// Tells whether an omitted construct is unsupported or damaged.
enum PageOmissionCause
{
    Unsupported     // The construct is valid but this reader has no decoder for it.
    Damaged         // The construct is malformed or its data cannot be read.
}

// Describes one construct a partially decoded page does not show.
struct PageOmission
{
    public
    {
        kind:    PageOmissionKind      // Which construct was omitted.
        cause:   PageOmissionCause     // Whether the reader lacks support or the file is damaged.
        name:    String                // Resource name or content operator, empty when the omitted construct has no name.
        message: String                // Technical reason reported by the decoder, in English, for diagnostics.
        bounds:  Math.Rectangle        // Omitted placement in displayed points from the page top-left, or empty when unknown.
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
    where ends parser
{
    return String.from(parser.stringValue(parser.dict(parser.dict(parser.catalogId, "URI"), "Base")))
}

// A direct value uses the key of its enclosing indirect object. A reference starts a new
// owner, even when that object came from a compressed stream and has no separate string key.
private func linkStringOwner(parser: *PdfParser, raw, resolved, enclosing: u32)->u32
{
    return parser.nodes[raw].kind == .Reference ? resolved : enclosing
}

private func readLinkAddress(parser: *PdfParser, action, actionOwner: u32)->String
{
    let raw     = parser.dictRaw(action, "URI")
    let address = parser.resolve(raw)
    let text    = parser.stringValue(address)
    if not text.count
    {
        return {}
    }

    let method = parser.stringEncryption.toString()
    if not parser.isEncrypted or method == "Identity"
    {
        return String.from(text)
    }

    // A repaired or compressed owner may lack its own key. In that case leave the address
    // unavailable rather than exposing bytes that could still be encrypted.
    let owner = linkStringOwner(parser, raw, address, actionOwner)
    if (method != "V2" and method != "AESV2" and method != "AESV3") or not parser.nodes[owner].hasObjectNumber
    {
        return {}
    }

    let plain = catch parser.decryptObjectBytes(owner, cast([..] const u8, text), method) { return {} }
    return String.from(cast(string, plain.toSlice()))
}

internal func decodePageLinks(parser: *PdfParser, pageId: u32, region: PageRegion, sources: [..] const PageSource, destinations: *DestinationResolver)->Array!{PageLink}
    where ends parser
{
    var result: #returntype
    let rawAnnotations = parser.dictRaw(pageId, "Annots")
    let annotations    = parser.resolve(rawAnnotations)
    if annotations == InvalidNode or parser.nodes[annotations].kind != .Array
    {
        return result
    }

    parser.readOptionalContent()
    let annotationsOwner = linkStringOwner(parser, rawAnnotations, annotations, pageId)
    let values = parser.nodes[annotations].values
    for node in values where parser.name(parser.dict(node, "Subtype")) == "Link"
    {
        if parser.hasOptionalContent and not parser.isOptionalContentVisible(parser.dict(node, "OC"))
        {
            continue
        }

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

        let rawAction = parser.dictRaw(node, "A")
        let action    = parser.resolve(rawAction)
        let kind      = parser.name(parser.dict(action, "S"))
        var dest      = parser.dict(node, "Dest")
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
            let annotationOwner = linkStringOwner(parser, node, parser.resolve(node), annotationsOwner)
            let actionOwner     = linkStringOwner(parser, rawAction, action, annotationOwner)
            var uri             = #move readLinkAddress(parser, action, actionOwner)
            if not uri.isEmpty()
            {
                link.kind = .Uri
                link.uri  = #move uri
            }
        }

        result.add(#move link)
    }

    return result
}
