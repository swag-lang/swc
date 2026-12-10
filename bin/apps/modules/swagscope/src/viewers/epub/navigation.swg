#global internal
#global namespace Viewers.Epub

using Core, Net

// One authored destination in the book's table of contents or landmarks.
struct NavigationEntry
{
    title:     String
    path:      String
    fragment:  String
    level:     u32 = 1
    chapter:   u64 = Swag.U64.Max
    landmark:  bool
    pageLabel: bool
}

private const NavigationLimit      = 4096_u64
private const NavigationDepthLimit = 64_u64

// Keeps XML parsing local and bounded; no DTD or entity is ever resolved.
struct Navigation
{
    entries:   Array!{NavigationEntry}
    landmarks: Array!{NavigationEntry}
    pages:     Array!{NavigationEntry}
    failure:   String
}

impl NavigationEntry
{
    // Resolves a local EPUB URL, including percent-encoded path and fragment components.
    func resolve(basePath, reference: string)->NavigationEntry
    {
        var result: #returntype
        if not reference.count
        {
            return result
        }

        let hash     = Utf8.indexOf(reference, '#'_rune)
        let path     = hash == Swag.U64.Max ? reference : reference[0 until hash]
        let query    = Utf8.indexOf(path, '?'_rune)
        let resource = query == Swag.U64.Max ? path : path[0 until query]
        if Utf8.contains(resource, ':'_rune) or
           Utf8.startsWith(resource, "/") or
           Utf8.contains(resource, "\\")
        {
            return result
        }

        let decoded = catch Url.decodeComponent(resource) { return result; }
        let local   = cast(string, decoded.toSlice())
        if Utf8.contains(local, ':'_rune) or
           Utf8.contains(local, "\\") or
           (local.count and local[0] == '/'_u8)
        {
            return result
        }

        result.path = local.count ? Package.resolvePath(Package.parentPath(basePath), local) : String.from(basePath)
        if hash != Swag.U64.Max
        {
            let fragment = catch Url.decodeComponent(reference[hash + 1 to]) { return NavigationEntry{}; }
            if not Utf8.isValid(fragment.toSlice())
            {
                return NavigationEntry{}
            }

            result.fragment = cast(string, fragment.toSlice())
        }

        return result
    }
}

private struct NavigationReader
{
    navigation:          Navigation
    stack:               Array!{u64}
    elements:            Array!{String}
    basePath:            string
    ncx:                 bool
    inNavigation:        bool
    landmarksNavigation: bool
    pagesNavigation:     bool
    navigationDepth:     u64
    depth:               u64
    listDepth:           u32
    labelDepth:          u64
    anchor:              u64 = Swag.U64.Max
    pageTarget:          u64 = Swag.U64.Max
}

private impl NavigationReader
{
    mtd add(reference: string, level: u32)->u64 fail
    {
        if .navigation.entries.count + .navigation.landmarks.count + .navigation.pages.count >= NavigationLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        var entry = NavigationEntry.resolve(.basePath, reference)
        entry.level     = Math.max(level, 1_u32)
        entry.landmark  = .landmarksNavigation
        entry.pageLabel = .pagesNavigation
        if .landmarksNavigation
        {
            .navigation.landmarks.add(#move entry)
            return .navigation.landmarks.count - 1
        }

        if .pagesNavigation
        {
            .navigation.pages.add(#move entry)
            return .navigation.pages.count - 1
        }

        .navigation.entries.add(#move entry)
        return .navigation.entries.count - 1
    }

    mtd start(token: *const Package.Token) fail
    {
        if .depth >= NavigationDepthLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        .depth += 1
        .elements.add(token.name)
        if not .inNavigation
        {
            var selected  = .ncx and (token.isElement("navMap") or token.isElement("pageList"))
            var toc       = false
            var landmarks = false
            var pages     = .ncx and token.isElement("pageList")
            if not .ncx and token.isElement("nav")
            {
                for word in Tokenize.split(token.attribute("epub:type") orelse "", ' '_u8)
                {
                    if word == "toc"
                    {
                        toc = true
                    }
                    else if word == "landmarks"
                    {
                        landmarks = true
                    }
                    else if word == "page-list"
                    {
                        pages = true
                    }
                }

                selected = toc or landmarks or pages
            }

            if selected
            {
                .inNavigation        = true
                .landmarksNavigation = landmarks and not toc
                .pagesNavigation     = pages and not toc and not landmarks
                .navigationDepth     = .depth
            }

            return
        }

        if .ncx
        {
            if token.isElement("navPoint") and not .pagesNavigation
            {
                let index = try .add("", cast(u32, .stack.count + 1))
                .stack.add(index)
            }
            else if token.isElement("pageTarget") and .pagesNavigation
            {
                .pageTarget = try .add("", 1)
            }
            else if ((not .stack.isEmpty() and not .pagesNavigation) or
                     (.pagesNavigation and .pageTarget != Swag.U64.Max)) and
                    token.isElement("navLabel")
            {
                .labelDepth = .depth
            }
            else if token.isElement("content") and .pagesNavigation and .pageTarget != Swag.U64.Max
            {
                let target = NavigationEntry.resolve(.basePath, token.attribute("src") orelse "")
                .navigation.pages[.pageTarget].path     = target.path
                .navigation.pages[.pageTarget].fragment = target.fragment
            }
            else if not .stack.isEmpty() and token.isElement("content")
            {
                let target = NavigationEntry.resolve(.basePath, token.attribute("src") orelse "")
                .navigation.entries[.stack.back()].path     = target.path
                .navigation.entries[.stack.back()].fragment = target.fragment
            }
        }
        else
        {
            if token.isElement("ol") or token.isElement("ul")
            {
                .listDepth += 1
            }
            else if token.isElement("a")
            {
                .anchor     = try .add(token.attribute("href") orelse "", .listDepth)
                .labelDepth = .depth
            }
        }
    }

    mtd end(token: *const Package.Token) fail
    {
        if not .depth or .elements.back() != token.name
        {
            fail Errors.InvalidFormatError{texts().err_ContentsInvalid}
        }

        discard .elements.popBack()
        if .inNavigation
        {
            if .depth == .labelDepth
            {
                .labelDepth = 0
                .anchor     = Swag.U64.Max
            }

            if .ncx and token.isElement("navPoint") and not .stack.isEmpty()
            {
                discard .stack.popBack()
            }

            if .ncx and token.isElement("pageTarget")
            {
                .pageTarget = Swag.U64.Max
            }

            if not .ncx and (token.isElement("ol") or token.isElement("ul")) and .listDepth
            {
                .listDepth -= 1
            }

            if .depth == .navigationDepth
            {
                .inNavigation        = false
                .landmarksNavigation = false
                .pagesNavigation     = false
            }
        }

        .depth -= 1
    }

    mtd text(text: string) fail
    {
        if not .inNavigation or not .labelDepth
        {
            return
        }

        let index = .pagesNavigation and .ncx ? .pageTarget :
                    (.ncx and not .stack.isEmpty() ? .stack.back() : .anchor)
        if index == Swag.U64.Max
        {
            return
        }

        var titleLength: u64
        if .pagesNavigation
        {
            titleLength = .navigation.pages[index].title.count
        }
        else if .landmarksNavigation
        {
            titleLength = .navigation.landmarks[index].title.count
        }
        else
        {
            titleLength = .navigation.entries[index].title.count
        }

        if titleLength + text.count > 4096
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        if .pagesNavigation
        {
            .navigation.pages[index].title += text
        }
        else if .landmarksNavigation
        {
            .navigation.landmarks[index].title += text
        }
        else
        {
            .navigation.entries[index].title += text
        }
    }
}

impl Navigation
{
    // Reads NCX navMap or the EPUB 3 nav marked `toc`, preserving authored nesting and order.
    func parse(source, basePath: string, ncx: bool)->Navigation fail
    {
        var reader = NavigationReader{basePath: basePath, ncx: ncx}
        var scan   = Package.Scanner.create(source)
        scan.allowDocumentType = true
        var token: Package.Token
        while scan.next(ref token)
        {
            switch token.kind
            {
            case .Start:
                try reader.start(ref token)
                if token.empty
                {
                    try reader.end(ref token)
                }

            case .End:
                try reader.end(ref token)

            case .Text:
                try reader.text(token.text)
            }
        }

        if scan.damaged or reader.depth
        {
            fail Errors.InvalidFormatError{texts().err_ContentsInvalid}
        }

        return #move reader.navigation
    }

    // Discards destinations outside the spine while preserving safe partial navigation.
    mtd bind(chapters: [..] const Chapter)
    {
        for ref entry in .entries
        {
            entry.title.trim()
            if entry.title.isEmpty() or entry.path.isEmpty()
            {
                continue
            }

            for chapter, index in chapters where chapter.path == entry.path
            {
                entry.chapter = index
                break
            }
        }

        for ref entry in .landmarks
        {
            entry.title.trim()
            if entry.title.isEmpty() or entry.path.isEmpty()
            {
                continue
            }

            for chapter, index in chapters where chapter.path == entry.path
            {
                entry.chapter = index
                break
            }
        }

        for ref entry in .pages
        {
            entry.title.trim()
            if entry.title.isEmpty() or entry.path.isEmpty()
            {
                continue
            }

            for chapter, index in chapters where chapter.path == entry.path
            {
                entry.chapter = index
                break
            }
        }
    }
}
