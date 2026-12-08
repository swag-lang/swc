#global #[Swag.Proven(.BoundCheck)]
#global namespace Pdf

using Core

// One document bookmark, in depth-first reading order.
public struct OutlineEntry
{
    public
    {
        title:     String                  // Owned bookmark title.
        level:     u32  = 1                // Hierarchy depth, starting at one.
        pageIndex: u64  = Swag.U64.Max     // Zero-based destination page. Max denotes a group or an unresolved destination.
        position:  Math.Point              // Destination in displayed page points, from its top-left corner.
        expanded:  bool = true             // Whether descendants of this entry are initially shown.
    }
}

internal func readOutline(parser: *PdfParser, sources: [..] const PageSource, destinations: *DestinationResolver, retainUntitled = false)->Array!{OutlineEntry}
{
    var result: #returntype
    let root  = parser.dict(parser.catalogId, "Outlines")
    let first = parser.dict(root, "First")
    if first == InvalidNode
    {
        return result
    }

    var pending: Array!{{node: u32, level: u32}}
    var visited: HashTable!{u32, bool}
    pending.add({node: first, level: 1})
    while pending.count
    {
        let item = pending.popBack()
        let node = parser.resolve(item.node)
        if node == InvalidNode or visited.contains(node)
        {
            continue
        }

        visited[node] = true
        var entry: OutlineEntry
        entry.level    = item.level
        entry.title    = #move decodePdfTextString(parser.stringValue(parser.dict(node, "Title")))
        entry.expanded = parser.integer(parser.dict(node, "Count")) >= 0

        var destination = parser.dict(node, "Dest")
        if destination == InvalidNode
        {
            let action = parser.dict(node, "A")
            if parser.name(parser.dict(action, "S")) == "GoTo"
            {
                destination = parser.dict(action, "D")
            }
        }

        let target = destinations.resolve(parser, sources, destination)
        entry.pageIndex = target.pageIndex
        entry.position  = target.position
        if retainUntitled or not entry.title.isEmpty()
        {
            result.add(#move entry)
        }

        let next  = parser.dict(node, "Next")
        let child = parser.dict(node, "First")
        if next != InvalidNode
        {
            pending.add({node: next, level: item.level})
        }

        if child != InvalidNode
        {
            pending.add({node: child, level: item.level + 1})
        }
    }

    return result
}
