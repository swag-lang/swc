#global internal
#global namespace Viewers.DiskUsage

using Core

private struct RankedFile
{
    id:          u32
    score:       u64
    name:        String
    reverseName: bool
}

private func compareRanks(left, right: *const RankedFile)->s32
{
    if left.score != right.score
    {
        return left.score < right.score ? -1 : 1
    }

    let order = Text.compareNames(left.name, right.name)
    if order
    {
        return left.reverseName ? -order : order
    }

    return left.id == right.id ? 0 : left.id < right.id ? -1 : 1
}

private func worstFirst(left, right: *const RankedFile)->s32 => compareRanks(right, left)

struct LargestScan
{
    query:   Query
    cursor:  u64
    matches: u64
    ranked:  PriorityQueue!{RankedFile}
}

impl LargestScan
{
    mtd advance(model: *const Model, query: *const Query, filter: *Text.NameFilter)
    {
        if not .cursor or
           .query.visibleRoot != query.visibleRoot or
           .query.allocated != query.allocated or
           .query.sortColumn != query.sortColumn or
           .query.descending != query.descending or
           .query.text != query.text or
           .query.hasTypeFilter != query.hasTypeFilter or
           .query.typeFilter != query.typeFilter
        {
            deref me = {}
            .query   = deref query
            .ranked.initialize(ref worstFirst)
        }

        let last = Math.min(model.entries.count, .cursor + 4096)
        while .cursor < last and not Swag.isCancelled()
        {
            let id    = cast(u32, .cursor)
            let entry = ref model.entries[id]
            .cursor += 1
            if entry.removed or
               entry.directory or
               not query.matches(entry, filter) or
               not model.containsEntry(query.visibleRoot, id)
            {
                continue
            }

            .matches += 1
            let bytes     = query.allocated ? entry.allocated : entry.bytes
            let score     = query.sortColumn == 0 ? 0_u64 : (query.descending ? Swag.U64.Max - bytes : bytes)
            let candidate = RankedFile{id, score, entry.name, query.sortColumn == 0 and query.descending}
            if .ranked.count == RowLimit
            {
                if compareRanks(ref candidate, .ranked.peekPtr()) >= 0
                {
                    continue
                }

                discard .ranked.pop()
            }

            .ranked.push(candidate)
        }
    }

    mtd const sorted()->Array!{u32}
    {
        var heap = .ranked
        var files: #returntype
        files.resize(heap.count)
        for index in reversed(files.count)
        {
            files[index] = heap.pop().id
        }

        return files
    }
}
