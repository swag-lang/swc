#global internal

using Core, Gui

// One term of a file search. The path before its last separator scopes it to matching directory trees.
// Without a name fragment, the directories themselves are results too.
struct FileSearchTerm
{
    leaf:     Text.NameTerm     // Fragment looked for in a name; empty when only the folder counts.
    folder:   String            // Folder pattern with its final separator, or empty without a scope.
    group:    u32
    excluded: bool
}

// One way to read a query: every group needs one of its terms, found in the name or above it.
struct FileSearchReading
{
    terms: Array!{FileSearchTerm}
}

// A file search written with the [[Core.Text.NameFilter]] syntax, where terms can also name folders.
//
// A term answers through the name of an entry or of any folder above it, but an entry has to carry
// one of the terms in its own name: `bistro .glb` finds `Bistro/scene.glb`, not all of `Bistro`.
struct FileSearchQuery
{
    text:     String
    readings: Array!{FileSearchReading}
}

impl FileSearchReading
{
    func create(text, folder: string)->FileSearchReading
    {
        var result: #returntype
        if folder.count
        {
            result.terms.add(FileSearchTerm{folder: folder})
        }

        let filter = assume Text.NameFilter.create(text, {comparisonType: .UnicodeNoCase}, wildcards: true)
        for ref parsed in filter.terms
        {
            let written   = parsed.text.toString()
            let separator = Utf8.lastIndexOf(written, '/'_rune)
            let leafStart = separator == Swag.U64.Max ? 0_u64 : separator + 1
            var term: FileSearchTerm
            term.folder   = written[until leafStart]
            term.leaf     = assume Text.NameTerm.create(written[leafStart to], {comparisonType: .UnicodeNoCase}, wildcards: not parsed.quoted)
            term.excluded = parsed.excluded
            term.group    = parsed.group + (folder.count ? 1_u32 : 0_u32)
            result.terms.add(#move term)
        }

        return result
    }

    // Reports whether an entry has to carry one of the terms in its own name.
    mtd const needsName()->bool
    {
        for ref term in .terms where not term.excluded and term.hasLeaf()
        {
            return true
        }

        return false
    }

    mtd matches(path: string, directory: bool)->bool
        where .terms keeps path
    {
        let needsName = .needsName()
        var named     = not needsName
        var at: u64
        while at < .terms.count
        {
            let group    = .terms[at].group
            var accepted = false
            while at < .terms.count and .terms[at].group == group
            {
                let term = ref .terms[at]
                let own  = term.matches(path, directory)
                named    = named or (own and not term.excluded and term.hasLeaf())
                accepted = accepted or (own or term.matchesAbove(path)) != term.excluded
                at       += 1
            }

            if not accepted
            {
                return false
            }
        }

        return named
    }

    // Adds the entries this reading accepts to `accepted`, and those whose own name answers every
    // group to `complete`. Returns false when interrupted.
    mtd search(index: *const FileIndex.Index, accepted, complete: *BitArray)->bool
    {
        let count     = index.count()
        let needsName = .needsName()
        var kept, whole, named: BitArray
        kept.resize(count, true)
        whole.resize(count, true)
        named.resize(count, not needsName)
        var ids: Array!{u32}
        var at:  u64
        while at < .terms.count
        {
            let group = .terms[at].group
            var anywhere, own: BitArray
            anywhere.resize(count)
            own.resize(count)
            while at < .terms.count and .terms[at].group == group
            {
                let term = ref .terms[at]
                at += 1
                discard term.search(index, ref ids, Swag.U64.Max)
                var found: BitArray
                found.resize(count)
                for id in ids
                {
                    found[id] = true
                }

                if not term.excluded
                {
                    own.orWith(found)
                    if term.hasLeaf()
                    {
                        named.orWith(found)
                    }
                }

                if not includeDescendants(index, ref found)
                {
                    return false
                }

                if term.excluded
                {
                    found.invert()
                    own.orWith(found)
                }

                anywhere.orWith(found)
            }

            kept.andWith(anywhere)
            whole.andWith(own)
        }

        kept.andWith(named)
        whole.andWith(kept)
        accepted.orWith(kept)
        complete.orWith(whole)
        return not Swag.isCancelled()
    }
}

impl FileSearchQuery
{
    func create(input: string)->FileSearchQuery
    {
        var result: #returntype
        result.text = input
        Path.normalize(ref result.text)

        let text = result.text.toString()
        result.readings.add(FileSearchReading.create(text, ""))

        // A folder can be typed or pasted with its spaces: `C:/Program Files/name` also names one folder.
        let separator = Utf8.lastIndexOf(text, '/'_rune)
        if separator != Swag.U64.Max
        {
            var folder = String.from(text[until separator + 1])
            folder.trimStart()
            if Utf8.contains(folder, ' '_rune) and
               not Utf8.contains(folder, '"'_rune) and
               not Utf8.contains(folder, '|'_rune)
            {
                result.readings.add(FileSearchReading.create(text[separator + 1 to], folder))
            }
        }

        return result
    }

    // Returns the folder patterns named by the query.
    mtd const folders()->Array!{String}
    {
        var result: #returntype
        for ref reading in .readings
        {
            for ref term in reading.terms where not term.folder.isEmpty()
            {
                result.add(term.folder)
            }
        }

        return result
    }

    mtd matches(path: string, directory: bool)->bool
    {
        for ref reading in .readings where reading.matches(path, directory)
        {
            return true
        }

        return false
    }

    // Describes `name` for a Lens row, marking every fragment found in it.
    //
    // Names carrying all the terms score above those completed by their folders.
    mtd describe(name: string)->Lens.Match
    {
        const FolderScore = 7000_s32
        var result: #returntype
        result.matched = true
        let terms = ref .readings.backPtr().terms
        var spans:  Array!{Text.NameSpan}
        var scored: bool
        for ref term in terms where not term.excluded and term.hasLeaf()
        {
            let first = spans.count
            term.leaf.appendMatches(name, ref spans)
            var score = FolderScore
            if spans.count != first and not term.leaf.wildcard
            {
                score = Lens.match(term.leaf.text, name).score
            }

            result.score = scored ? Math.min(result.score, score) : score
            scored       = true
        }

        for span in Text.mergeSpans(ref spans)
        {
            result.spans.add(Lens.Span{cast(u32, span.start), cast(u32, span.length)})
        }

        return result
    }

    // Finds the matching entries, those whose own name carries every term first.
    mtd search(index: *const FileIndex.Index, ids: *Array!{u32}, limit: u64)->u64
        where ends ids
    {
        ids.clear()
        let count = index.count()
        if not count
        {
            return 0
        }

        if .readings.count == 1
        {
            let terms = ref .readings[0].terms
            if terms.isEmpty()
            {
                return index.search("", ids, limit)
            }

            if terms.count == 1 and not terms[0].excluded
            {
                return terms[0].search(index, ids, limit)
            }
        }

        var accepted, complete: BitArray
        accepted.resize(count)
        complete.resize(count)
        for ref reading in .readings where not reading.search(index, ref accepted, ref complete)
        {
            return 0
        }

        for wanted in [true, false]
        {
            for id in count where accepted[id] and complete[id] == wanted
            {
                if ids.count == limit
                {
                    break
                }

                ids.add(cast(u32, id))
            }
        }

        return accepted.countSetBits()
    }
}

impl FileSearchTerm
{
    mtd const hasLeaf()->bool => not .leaf.text.isEmpty()

    // Reports whether the entry itself answers the term.
    mtd matches(path: string, directory: bool)->bool
        where .leaf keeps path
        where ends .leaf
        where ends any Parser.RegExp
    {
        if .hasLeaf() and not .leaf.isMatch(Path.fileName(path) orelse path)
        {
            return false
        }

        if .folder.isEmpty()
        {
            return true
        }

        let folder = not .hasLeaf() and directory ? path : (Path.directoryName(path) orelse "")
        return .containsScope(folder)
    }

    // Reports whether a folder above `path` answers the term.
    mtd matchesAbove(path: string)->bool
        where .leaf keeps path
        where ends .leaf
        where ends any Parser.RegExp
    {
        var current = path
        for
        {
            let parent = Path.directoryName(current) orelse ""
            if not parent.count or parent == current
            {
                return false
            }

            if .matches(parent, true)
            {
                return true
            }

            current = parent
        }
    }

    // Finds the entries that answer the term themselves.
    mtd search(index: *const FileIndex.Index, ids: *Array!{u32}, limit: u64)->u64
        where ends .leaf
        where ends any Parser.RegExp
        where ends ids
    {
        if not .leaf.wildcard
        {
            return .searchFragment(index, .leaf.text, ids, limit)
        }

        // The longest literal run narrows the names the whole pattern has to read.
        var fragment = ""
        for run in Tokenize.splitAny(.leaf.text, ['*'_rune, '?'_rune]) where run.count > fragment.count
        {
            fragment = run
        }

        discard .searchFragment(index, fragment, ids, Swag.U64.Max)
        var kept: u64
        for id in deref ids where .leaf.isMatch(index.name(id))
        {
            if kept < limit
            {
                ids[kept] = id
            }

            kept += 1
        }

        ids.resize(Math.min(kept, limit))
        return kept
    }

    private mtd searchFragment(index: *const FileIndex.Index, name: string, ids: *Array!{u32}, limit: u64)->u64
    {
        if .folder.isEmpty() or not index.count()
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

        let folderPattern = .folder.toString()[until .folder.count - 1]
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

        var inside: BitArray
        inside.resize(index.count())
        for id in anchors
        {
            inside[id] = true
        }

        if not includeDescendants(index, ref inside)
        {
            ids.clear()
            return 0
        }

        let includeFolders = not .hasLeaf()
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

        let folderPattern = .folder.toString()
        if absoluteScope(folderPattern)
        {
            return Utf8.startsWith(path, folderPattern, .UnicodeNoCase)
        }

        var start: u64
        for
        {
            let at = Utf8.indexOf(path, folderPattern, start, .UnicodeNoCase)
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
        let folderPattern = .folder.toString()
        let suffix        = folderPattern[until folderPattern.count - 1]
        let folder        = Utf8.endsWith(path, "/") ? path[until path.count - 1] : path
        if absoluteScope(folderPattern)
        {
            return Utf8.compare(folder, suffix, .UnicodeNoCase) == 0
        }

        // Two cases of a letter can differ in byte width: whole components are compared.
        if Utf8.compare(folder, suffix, .UnicodeNoCase) == 0
        {
            return true
        }

        for byte, index in cast([..] const u8, folder) where byte == '/'
        {
            if Utf8.compare(folder[index + 1 to], suffix, .UnicodeNoCase) == 0
            {
                return true
            }
        }

        return false
    }
}

// Extends `inside` to everything below its entries. Returns false when interrupted.
//
// Parents have smaller identifiers, so one pass spreads the scope without rebuilding any path.
private func includeDescendants(index: *const FileIndex.Index, inside: *BitArray)->bool
{
    for id in 1 until inside.count
    {
        if id % 4096 == 0 and Swag.isCancelled()
        {
            return false
        }

        if inside[index.parent(cast(u32, id))]
        {
            inside[id] = true
        }
    }

    return true
}

private func absoluteScope(folderPattern: string)->bool
{
    return folderPattern[0] == '/' or (WINDOWS and folderPattern.count >= 2 and folderPattern[1] == ':')
}
