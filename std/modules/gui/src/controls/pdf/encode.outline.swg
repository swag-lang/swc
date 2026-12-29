#global #[Swag.StrictSafety]
#global namespace Pdf

using Core, Core.Errors

// Positions are offsets from the root outline object. Zero is also the parent of top-level entries.
private struct OutlinePlacement
{
    parent:   u32
    previous: u32
    next:     u32
    first:    u32
    last:     u32
    visible:  u64
}

private func arrangeOutline(entries: [..] const OutlineEntry)->Array!{OutlinePlacement} fail
{
    var result: #returntype
    result.resize(entries.count + 1)
    var ancestors: Array!{u32}
    ancestors.add(0)
    for ref entry, index in entries
    {
        let level = cast(u64, entry.level)
        if not level or level > ancestors.count
        {
            fail BadParameterError{"invalid PDF bookmark depth"}
        }

        let offset   = cast(u32, index + 1)
        let parent   = ancestors[level - 1]
        let previous = result[parent].last
        result[offset].parent   = parent
        result[offset].previous = previous
        if previous
        {
            result[previous].next = offset
        }
        else
        {
            result[parent].first = offset
        }

        result[parent].last = offset
        ancestors.resize(level + 1)
        ancestors[level] = offset
    }

    for var offset = entries.count; offset != 0; offset -= 1
    {
        let node = ref result[offset]
        result[node.parent].visible += 1 + (entries[offset - 1].expanded ? node.visible : 0)
    }

    return result
}

private impl Writer
{
    mtd appendOutlineReference(key: string, root, offset: u32)
    {
        if offset
        {
            .append(key)
            .appendReference(root + offset)
        }
    }

    mtd appendOutlineChildren(node: *const OutlinePlacement, root: u32, expanded: bool)
    {
        if node.first
        {
            .appendOutlineReference(" /First ", root, node.first)
            .appendOutlineReference(" /Last ", root, node.last)
            .append(expanded ? " /Count " : " /Count -")
            .appendUnsigned(node.visible)
        }
    }

    mtd writeOutline(document: *const Document, pages: [..] const PageObjects, root: u32) fail
    {
        let layout = #move try arrangeOutline(document.outline.toSlice())
        .beginObject(root)
        .append("<< /Type /Outlines")
        .appendOutlineChildren(ref layout[0], root, true)
        .append(" >>\n")
        .endObject()

        for ref entry, index in document.outline
        {
            let offset = cast(u32, index + 1)
            let node   = ref layout[offset]
            .beginObject(root + offset)
            .append("<< /Title ")
            var title: String
            try appendPdfUnicodeString(ref title, entry.title.toString())
            .append(title.toString())
            .append(" /Parent ")
            .appendReference(root + node.parent)
            .appendOutlineReference(" /Prev ", root, node.previous)
            .appendOutlineReference(" /Next ", root, node.next)
            .appendOutlineChildren(node, root, entry.expanded)

            if entry.pageIndex != Swag.U64.Max
            {
                if entry.pageIndex >= pages.count
                {
                    fail BadParameterError{"PDF bookmark destination exceeds the document page count"}
                }

                let y = document.pages[entry.pageIndex].height - entry.position.y
                if not Math.isFinite(entry.position.x) or not Math.isFinite(y)
                {
                    fail BadParameterError{"invalid PDF bookmark position"}
                }

                .append(" /Dest [")
                .appendReference(pages[entry.pageIndex].page)
                .append(" /XYZ ")
                var coordinates: String
                appendPdfPoint(ref coordinates, {entry.position.x, y}, " null]")
                .append(coordinates.toString())
            }

            .append(" >>\n")
            .endObject()
        }
    }
}
