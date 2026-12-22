#global internal

using Core

// A separated query names a parent path and an optional name fragment within it.
// A trailing separator selects the named directory itself.
struct FileSearchQuery
{
    text: String
    leafStart: u64
    directoryOnly: bool
}

impl FileSearchQuery
{
    func create(input: string)->FileSearchQuery
    {
        var result: #returntype
        result.text = input
        Path.normalize(ref result.text)

        let text = result.text.toString()
        var end = text.count
        while end and text[end - 1] == '/'
        {
            end -= 1
        }
        result.directoryOnly = end != text.count
        result.text.removeBack(text.count - end)

        let separator = Utf8.lastIndexOf(result.text, '/'_rune)
        result.leafStart = separator == Swag.U64.Max ? 0 : separator + 1
        return result
    }

    mtd const name()->string => .text.toString()[.leafStart to]

    mtd const matches(path: string, directory: bool)->bool
    {
        let name = .name()
        if .directoryOnly
        {
            if not directory or Utf8.compare(Path.fileName(path) orelse withoutTrailingSeparator(path), name, .Latin1NoCase) != 0
            {
                return false
            }
        }
        else if Utf8.indexOf(Path.fileName(path) orelse path, name, comparisonType: .Latin1NoCase) == Swag.U64.Max
        {
            return false
        }

        if not .leafStart
        {
            return true
        }

        let parent = Path.directoryName(path) orelse ""
        let query = .text.toString()[until .leafStart]
        if query[0] == '/' or (WINDOWS and query.count >= 2 and query[1] == ':')
        {
            return Utf8.compare(withoutTrailingSeparator(parent), withoutTrailingSeparator(query), .Latin1NoCase) == 0
        }

        // A relative parent must end at a component boundary, e.g. Perso is distinct from MonPerso.
        let suffix = withoutTrailingSeparator(query)
        let folder = withoutTrailingSeparator(parent)
        return Utf8.endsWith(folder, suffix, .Latin1NoCase) and
               (folder.count == suffix.count or folder[folder.count - suffix.count - 1] == '/')
    }

    mtd const search(index: *const FileIndex.Index, ids: *Array!{u32}, limit: u64)->u64
    {
        if not .directoryOnly and not .leafStart
        {
            return index.search(.name(), ids, limit)
        }

        let query = me
        return index.search(.name(), ids, limit, accept: func|query, index|(id)
        {
            let directory = index.entry(id).attributes.has(.Directory)
            return (directory or not query.directoryOnly) and query.matches(index.path(id), directory)
        })
    }
}

private func withoutTrailingSeparator(path: string)->string
{
    return Utf8.endsWith(path, "/") ? path[until path.count - 1] : path
}
