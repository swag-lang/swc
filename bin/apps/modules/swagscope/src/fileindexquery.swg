#global internal

using Core

// The path before the last separator scopes the search to matching directory trees.
// Without a name fragment, the directories themselves are results too.
struct FileSearchQuery
{
    text:      String
    leafStart: u64
}

impl FileSearchQuery
{
    func create(input: string)->FileSearchQuery
    {
        var result: #returntype
        result.text = input
        Path.normalize(ref result.text)

        let separator = Utf8.lastIndexOf(result.text, '/'_rune)
        result.leafStart = separator == Swag.U64.Max ? 0 : separator + 1
        return result
    }

    mtd const name()->string => .text.toString()[.leafStart to]

    mtd const matches(path: string, directory: bool)->bool
    {
        let name = .name()
        if name.count and Utf8.indexOf(Path.fileName(path) orelse path, name, comparisonType: .Latin1NoCase) == Swag.U64.Max
        {
            return false
        }

        if not .leafStart
        {
            return true
        }

        let folder = not name.count and directory ? path : (Path.directoryName(path) orelse "")
        return .containsScope(folder)
    }

    mtd const search(index: *const FileIndex.Index, ids: *Array!{u32}, limit: u64)->u64
    {
        let name = .name()
        if not .leafStart or not index.count()
        {
            return index.search(name, ids, limit)
        }

        let root = index.path(0)
        if .containsScope(root)
        {
            // An index can start below a requested folder, without containing that folder's row.
            let includeRoot = .matches(root, true)
            return index.search(name, ids, limit, accept: func|includeRoot|(id)->bool => id != 0 or includeRoot)
        }

        let folderPattern = .text.toString()[until .leafStart - 1]
        let separator     = Utf8.lastIndexOf(folderPattern, '/'_rune)
        let folderName    = separator == Swag.U64.Max ? folderPattern : folderPattern[separator + 1 to]
        let query         = me
        var anchors: Array!{u32}
        discard index.search(folderName,
                             ref anchors,
                             accept: func|query, index|(id)
                             {
                                 return index.entry(id).attributes.has(.Directory) and query.isScopeRoot(index.path(id))
                             })
        if anchors.isEmpty()
        {
            ids.clear()
            return 0
        }

        // Parents have smaller identifiers. Propagate scope once without reconstructing a path for every hit.
        var inside: BitArray
        inside.resize(index.count())
        for id in anchors
        {
            inside[id] = true
        }

        for id in 1 until inside.count
        {
            if id % 4096 == 0 and Swag.isCancelled()
            {
                ids.clear()
                return 0
            }

            if inside[index.parent(cast(u32, id))]
            {
                inside[id] = true
            }
        }

        let includeFolders = name.count == 0
        return index.search(name,
                            ids,
                            limit,
                            accept: func|ref inside, index, includeFolders|(id)
                            {
                                return includeFolders ? inside[id] : id != 0 and inside[index.parent(id)]
                            })
    }

    private mtd const containsScope(path: string)->bool
    {
        if .isScopeRoot(path)
        {
            return true
        }

        let folderPattern = .text.toString()[until .leafStart]
        if absoluteScope(folderPattern)
        {
            return Utf8.startsWith(path, folderPattern, .Latin1NoCase)
        }

        var start: u64
        while true
        {
            let at = Utf8.indexOf(path, folderPattern, start, .Latin1NoCase)
            if at == Swag.U64.Max
            {
                return false
            }

            if at == 0 or path[at - 1] == '/'
            {
                return true
            }

            start = at + 1
        }
    }

    private mtd const isScopeRoot(path: string)->bool
    {
        let folderPattern = .text.toString()[until .leafStart]
        let suffix        = folderPattern[until folderPattern.count - 1]
        let folder        = Utf8.endsWith(path, "/") ? path[until path.count - 1] : path
        if absoluteScope(folderPattern)
        {
            return Utf8.compare(folder, suffix, .Latin1NoCase) == 0
        }

        return Utf8.endsWith(folder, suffix, .Latin1NoCase) and
               (folder.count == suffix.count or folder[folder.count - suffix.count - 1] == '/')
    }
}

private func absoluteScope(folderPattern: string)->bool
{
    return folderPattern[0] == '/' or (WINDOWS and folderPattern.count >= 2 and folderPattern[1] == ':')
}
