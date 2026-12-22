#global internal
#global namespace Viewers.DiskUsage

using Core

const MapEntryLimit = 2048_u64
const RowLimit      = 80_000_u64

enum ResultMode
{
    Tree
    Largest
    Duplicates
}

enum TypeSortColumn
{
    Extension
    Size
    Files
}

struct Query
{
    text:           String
    typeFilter:     String
    hasTypeFilter:  bool
    visibleRoot:    u32
    selected:       u32  = NoEntry
    reveal:         bool
    sortColumn:     u32  = 1
    descending:     bool = true
    allocated:      bool
    mode:           ResultMode
    typeSort:       TypeSortColumn = .Size
    typeDescending: bool = true
}

impl Query
{
    mtd const hasFilter()->bool => .hasTypeFilter or not .text.isEmpty()

    // Reports whether `entry` is shown; `filter` is the prepared form of `text`.
    mtd const matches(entry: *const Entry, filter: *Text.NameFilter)->bool
    {
        return (not .hasTypeFilter or entry.extension == .typeFilter) and filter.isMatch(entry.path)
    }
}

struct DisplayEntry
{
    id:                u32
    path:              String
    name:              String
    extension:         String
    failure:           String
    bytes:             u64
    allocated:         u64
    files:             u64
    unknownAllocation: u64
    directory:         bool
    mountPoint:        bool
    link:              bool
    sharedAllocation:  bool
}

struct Row
{
    entry:      DisplayEntry
    depth:      u16
    expanded:   bool
    expandable: bool     // Whether the row is a folder that holds something to show.
    group:      u32
}

struct FileType
{
    name:              String
    bytes:             u64
    allocated:         u64
    unknownAllocation: u64
    files:             u64
}

struct MapEntry
{
    entry:         DisplayEntry
    bytes:         u64
    children:      Array!{u32}
    colorIndex:    u32
    alternateTone: bool
}

struct UsageBreakdown
{
    types:     Array!{FileType}
    map:       Array!{MapEntry}
    mapDepth:  u32
    mapIndex:  HashTable!{u32, u32}
    typeIndex: HashTable!{String, u32}
}

struct BreakdownCache
{
    root:           u32 = NoEntry
    entryCount:     u64
    failures:       u64
    allocated:      bool
    typeSort:       TypeSortColumn
    typeDescending: bool
    breakdown:      UsageBreakdown
}

struct Projection
{
    using breakdown:  UsageBreakdown
    allocated:        bool
    mode:             ResultMode
    filtered:         bool
    root:             DisplayEntry
    rows:             Array!{Row}
    omittedRows:      u64
    rowIndex:         HashTable!{u32, u32}
    space:            Directory.VolumeSpace
    failures:         u64
    duplicateGroups:  u64
    duplicateSkipped: u64
    duplicatesReady:  bool
    ready:            bool
}

private struct MapCandidate
{
    id:    u32
    bytes: u64
}

private func compareMapCandidates(left, right: *const MapCandidate)->s32
{
    if left.bytes != right.bytes
    {
        return left.bytes < right.bytes ? -1 : 1
    }

    return left.id == right.id ? 0 : left.id > right.id ? -1 : 1
}

impl Projection
{
    mtd const entry(id: u32)->maybe *const DisplayEntry
    {
        if let row = .rowIndex.tryFind(id)
        {
            return ref .rows[row.value].entry
        }

        if let tile = .mapIndex.tryFind(id)
        {
            return ref .map[tile.value].entry
        }

        return null
    }
}

struct ProjectionBuilder
{
    model:            *const Model
    query:            *const Query
    filter:           *Text.NameFilter
    result:           *Projection
    expanded:         *const HashSet!{u32}
    collapsedMatches: *const HashSet!{u32}
    matchingFolders:  HashSet!{u32}
}

private func displayEntry(id: u32, entry: *const Entry)->DisplayEntry
{
    return {id: id,
            path: entry.path,
            name: entry.name,
            extension: entry.extension,
            failure: entry.failure,
            directory: entry.directory,
            mountPoint: entry.mountPoint,
            link: entry.link,
            bytes: entry.bytes,
            allocated: entry.allocated,
            files: entry.files,
            unknownAllocation: entry.unknownAllocation,
            sharedAllocation: entry.sharedAllocation}
}

impl ProjectionBuilder
{
    mtd build(duplicates: *const DuplicateScan, duplicatesReady: bool, largest: *const LargestScan, cache: *BreakdownCache)
    {
        let root = .query.visibleRoot
        .result.root             = displayEntry(root, ref .model.entries[root])
        .result.space            = .model.space
        .result.failures         = .model.failures
        .result.allocated        = .query.allocated
        .result.mode             = .query.mode
        .result.filtered         = .query.hasFilter()
        .result.duplicateGroups  = duplicates.groupCount()
        .result.duplicateSkipped = duplicates.skipped
        .result.duplicatesReady  = duplicatesReady

        let cached = cache.root == root and
                     cache.entryCount == .model.entries.count and
                     cache.failures == .model.failures and
                     cache.allocated == .query.allocated and
                     cache.typeSort == .query.typeSort and
                     cache.typeDescending == .query.typeDescending
        let filteredTree = .query.mode == .Tree and .query.hasFilter()
        let rootChildren = ref .model.entries[0].children
        let wholeModel   = root == 0 or (rootChildren.count == 1 and rootChildren[0] == root)
        let useTotals    = not cached and .model.tracksTypes and wholeModel
        if useTotals
        {
            for extension, totals in .model.fileTypes
            {
                discard extension
                .result.types.add(totals)
            }
        }

        let gatherTypes = not cached and not useTotals
        if gatherTypes or filteredTree
        {
            var types: HashTable!{String, u64}
            let visit = func|builder = me, gatherTypes, filteredTree, root, types = ref types|(id: u32)
            {
                if gatherTypes
                {
                    builder.addFileType(types, id)
                }

                if filteredTree and builder.matches(id)
                {
                    builder.includeAncestors(id, root)
                }
            }

            .model.visitFiles(root, visit)
        }

        if Swag.isCancelled()
        {
            return
        }

        if .query.mode == .Duplicates
        {
            for number in duplicates.groupCount()
            {
                for id in duplicates.groupMembers(number) where .matches(id)
                {
                    .appendRow(id, 0, cast(u32, number + 1))
                }
            }
        }
        else if .query.mode == .Largest
        {
            for id in largest.sorted()
            {
                .appendRow(id, 0)
            }

            .result.omittedRows = largest.matches - .result.rows.count
        }
        else
        {
            for child in .sortedChildren(root, filteredTree)
            {
                .appendTree(child, 0, filteredTree)
            }
        }

        if cached
        {
            .result.breakdown = cache.breakdown
        }
        else
        {
            .finishFileTypes()
            discard .appendMap(root, 0, MapEntryLimit)
            if not Swag.isCancelled()
            {
                deref cache = {root, .model.entries.count, .model.failures, .query.allocated,
                               .query.typeSort, .query.typeDescending, .result.breakdown}
            }
        }

        .result.ready = not Swag.isCancelled()
    }

    private mtd matches(id: u32)->bool
    {
        return .query.matches(ref .model.entries[id], .filter)
    }

    private mtd includeAncestors(id, root: u32)
    {
        var parent = .model.entries[id].parent
        while parent != root and not .matchingFolders.contains(parent)
        {
            .matchingFolders.add(parent)
            parent = .model.entries[parent].parent
        }
    }

    private mtd size(id: u32)->u64
    {
        let entry = ref .model.entries[id]
        return .query.allocated ? entry.allocated : entry.bytes
    }

    private mtd compare(left, right: u32)->s32
    {
        let first  = ref .model.entries[left]
        let second = ref .model.entries[right]
        if .query.sortColumn == 1
        {
            let firstSize  = .size(left)
            let secondSize = .size(right)
            if firstSize != secondSize
            {
                return (firstSize < secondSize) == .query.descending ? 1 : -1
            }
        }

        let order = Text.compareNames(first.name, second.name)
        return .query.sortColumn == 0 and .query.descending ? -order : order
    }

    private mtd sortedChildren(parent: u32, filtered: bool)->Array!{u32}
    {
        let children = ref .model.entries[parent].children
        var sorted: #returntype
        if filtered
        {
            for id in children
            {
                let directory = .model.entries[id].directory
                if directory ? .matchingFolders.contains(id) : .matches(id)
                {
                    sorted.add(id)
                }
            }
        }
        else
        {
            sorted = deref children
        }

        let builder = me
        sorted.sort(func|builder|(first, second)->s32 => builder.compare(first, second))
        return sorted
    }

    private mtd mapChildren(parent: u32, limit: u64)->Array!{u32}
    {
        let children = ref .model.entries[parent].children
        if children.count <= limit * 2
        {
            var sorted  = deref children
            let builder = me
            sorted.sort(func|builder|(a, b)->s32
            {
                let first  = MapCandidate{a, builder.size(a)}
                let second = MapCandidate{b, builder.size(b)}
                return -compareMapCandidates(ref first, ref second)
            })

            return sorted
        }

        // The map can visit at most this many direct children, even if they have no descendants.
        // A heap keeps only that many candidates and exposes the lightest one for replacement.
        var candidates = PriorityQueue!{MapCandidate}.create(ref compareMapCandidates)
        candidates.reserve(limit)
        for id in children
        {
            if Swag.isCancelled()
            {
                return {}
            }

            let candidate = MapCandidate{id, .size(id)}
            if not candidate.bytes
            {
                continue
            }

            if candidates.count == limit
            {
                if compareMapCandidates(ref candidate, candidates.peekPtr()) <= 0
                {
                    continue
                }

                discard candidates.pop()
            }

            candidates.push(candidate)
        }

        var sorted: #returntype
        sorted.resize(candidates.count)
        for index in reversed(sorted.count)
        {
            sorted[index] = candidates.pop().id
        }

        return sorted
    }

    private mtd appendRow(id: u32, depth: u16, group = 0_u32, expanded = false)
    {
        if Swag.isCancelled()
        {
            return
        }

        if .result.rows.count >= RowLimit
        {
            .result.omittedRows += 1
            return
        }

        .result.rowIndex.add(id, cast(u32, .result.rows.count))
        .result.rows.add({entry: displayEntry(id, ref .model.entries[id]),
                          depth: depth,
                          expanded: expanded,
                          expandable: .model.entries[id].directory and not .model.entries[id].children.isEmpty(),
                          group: group})
    }

    private mtd appendTree(id: u32, depth: u16, filtered: bool)
    {
        let entry    = ref .model.entries[id]
        let expanded = entry.directory and
                       (filtered ? not .collapsedMatches.contains(id) : .expanded.contains(id))
        .appendRow(id, depth, expanded: expanded)
        if expanded and depth < 128 and not Swag.isCancelled()
        {
            for child in .sortedChildren(id, filtered)
            {
                .appendTree(child, depth + 1, filtered)
            }
        }
    }

    private mtd addFileType(index: *HashTable!{String, u64}, id: u32)
    {
        let entry = ref .model.entries[id]
        var at: u64
        if let found = index.tryFind(entry.extension)
        {
            at = found.value
        }
        else
        {
            at = .result.types.count
            index.add(entry.extension, at)
            .result.types.add({name: entry.extension})
        }

        let item = ref .result.types[at]
        item.bytes             += entry.bytes
        item.allocated         += entry.allocated
        item.unknownAllocation += entry.unknownAllocation
        item.files             += 1
    }

    private mtd finishFileTypes()
    {
        let allocated  = .query.allocated
        let column     = .query.typeSort
        let descending = .query.typeDescending
        .result.types.sort(func|allocated, column, descending|(first, second)->s32
        {
            let name = Text.compareNames(first.name, second.name)
            if column == .Extension
            {
                return descending ? -name : name
            }

            let left  = allocated ? first.allocated : first.bytes
            let right = allocated ? second.allocated : second.bytes
            let a     = column == .Files ? first.files : left
            let b     = column == .Files ? second.files : right
            return a == b ? name : ((a > b) == descending ? -1 : 1)
        })

        for item, number in .result.types
        {
            .result.typeIndex.add(item.name, cast(u32, number))
        }
    }

    private mtd appendMap(id: u32, depth: u32, budget: u64)->u32
    {
        let position = cast(u32, .result.map.count)
        .result.mapDepth = Math.max(.result.mapDepth, depth)
        .result.mapIndex.add(id, position)
        let entry = ref .model.entries[id]
        let path  = entry.path.toString()
        .result.map.add({entry: displayEntry(id, entry),
                         bytes: .size(id),
                         colorIndex: mapColorIndex(path),
                         alternateTone: mapAlternateTone(path)})
        if depth >= 24 or budget <= 1 or Swag.isCancelled()
        {
            return position
        }

        let bytes = .size(id)
        if not bytes
        {
            return position
        }

        var remaining = budget - 1
        for child in .mapChildren(id, remaining) where .size(child) != 0
        {
            let weight      = cast(f64, .size(child)) / cast(f64, bytes)
            let childBudget = Math.clamp(cast(u64, cast(f64, budget - 1) * weight), 1_u64, remaining)
            let before      = .result.map.count
            let index       = .appendMap(child, depth + 1, childBudget)
            remaining -= .result.map.count - before
            .result.map[position].children.add(index)
            if not remaining or Swag.isCancelled()
            {
                break
            }
        }

        return position
    }
}
