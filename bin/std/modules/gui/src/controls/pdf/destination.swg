#global namespace Pdf

using Core

internal struct PageRegion
{
    box:        Math.Rectangle
    mediaBox:   Math.Rectangle
    cropBox:    Math.Rectangle
    hasCropBox: bool
    rotate:     s64
}

internal impl PageRegion
{
    mtd const displayedSize()->Math.Point
    {
        if .rotate == 90 or .rotate == 270
        {
            return {.box.height, .box.width}
        }

        return {.box.width, .box.height}
    }
}

// Converts from PDF user space to the cropped and rotated page's top-left origin.
internal func displayedPagePoint(point: Math.Point, region: PageRegion)->Math.Point
{
    let x = point.x - region.box.x
    let y = point.y - region.box.y
    switch region.rotate
    {
    case 90:  return Math.Point{x: y, y: x}
    case 180: return Math.Point{region.box.width - x, y}
    case 270: return Math.Point{region.box.height - y, region.box.width - x}
    default:  return Math.Point{x, region.box.height - y}
    }
}

internal struct DestinationResolver
{
    names:       HashTable!{String, u32}
    pages:       HashTable!{u32, u64}
    loadedNames: bool
}

impl DestinationResolver
{
    mtd resolve(parser: *PdfParser, sources: [..] const PageSource, node: u32)->{pageIndex: u64, position: Math.Point}
    {
        var result:  #returntype = {pageIndex: Swag.U64.Max, position: {}}
        var destination = node
        var visited: HashTable!{u32, bool}
        while destination != InvalidNode and parser.nodes[destination].kind != .Array
        {
            if visited.contains(destination)
            {
                return result
            }

            visited[destination] = true
            let kind = parser.nodes[destination].kind
            if kind == .Dictionary
            {
                destination = parser.dict(destination, "D")
            }
            else if kind == .Name or kind == .String
            {
                let name = String.from(parser.nodes[destination].text.toString())
                .loadNames(parser)
                let found = .names.tryFind(name)
                destination = found ? parser.resolve(found.value) : parser.dict(parser.dict(parser.catalogId, "Dests"), name.toString())
            }
            else
            {
                return result
            }
        }

        if destination == InvalidNode
        {
            return result
        }

        let values = parser.nodes[destination].values
        if values.count < 2
        {
            return result
        }

        if .pages.isEmpty()
        {
            for source, index in sources
            {
                .pages[source.objectId] = index
            }
        }

        let page = .pages.tryFind(parser.resolve(values[0]))
        if not page
        {
            return result
        }

        result.pageIndex = page.value
        let source = sources[page.value]
        var outcome: Swag.Error
        var region:  PageRegion
        catch { region = try pageBox(parser, source.objectId, source.mediaBoxId, source.cropBoxId, source.rotate) } into outcome
        if outcome.value() != null
        {
            return result
        }

        let mode = parser.name(values[1])
        if mode == "Fit" or mode == "FitB"
        {
            return result
        }

        var x = region.box.x
        var y = region.box.bottom()
        if (mode == "XYZ" or mode == "FitV" or mode == "FitBV" or mode == "FitR") and values.count > 2
        {
            x = cast(f32, parser.number(values[2], x))
        }

        if mode == "XYZ" and values.count > 3
        {
            y = cast(f32, parser.number(values[3], y))
        }
        else if (mode == "FitH" or mode == "FitBH") and values.count > 2
        {
            y = cast(f32, parser.number(values[2], y))
        }
        else if mode == "FitR" and values.count > 5
        {
            y = cast(f32, parser.number(values[5], y))
        }

        let point = displayedPagePoint({x, y}, region)
        if Math.isFinite(point.x) and Math.isFinite(point.y)
        {
            result.position = point
        }

        return result
    }

    mtd loadNames(parser: *PdfParser)
    {
        if .loadedNames
        {
            return
        }

        .loadedNames = true
        var pendingNames: Array!{u32}
        var visitedNames: HashTable!{u32, bool}
        let catalog = parser.catalogId
        pendingNames.add(parser.dict(parser.dict(catalog, "Names"), "Dests"))
        while pendingNames.count
        {
            let node = parser.resolve(pendingNames.popBack())
            if node == InvalidNode or visitedNames.contains(node)
            {
                continue
            }

            visitedNames[node] = true
            let pairsId = parser.dict(node, "Names")
            if pairsId != InvalidNode and parser.nodes[pairsId].kind == .Array
            {
                let pairs = parser.nodes[pairsId].values
                var index = 0_u64
                while index + 1 < pairs.count
                {
                    let name = String.from(parser.stringValue(pairs[index]))
                    .names[name] = pairs[index + 1]
                    index        += 2
                }
            }

            let kidsId = parser.dict(node, "Kids")
            if kidsId != InvalidNode and parser.nodes[kidsId].kind == .Array
            {
                let kids = parser.nodes[kidsId].values
                for child in kids
                {
                    pendingNames.add(child)
                }
            }
        }
    }
}
