#global internal
#global namespace Viewers.Epub

using Core

// One spine link to a note stored outside the reading order.
struct FootnoteReference
{
    sourceChapter:  u64
    targetPath:     String
    targetFragment: String
}

// Safe, authored footnote references collected from spine documents.
struct FootnoteCatalog
{
    references: Array!{FootnoteReference}
}

private const FootnoteReferenceLimit = 4096_u64
private const FootnoteDepthLimit     = 64_u64
private func footnoteSourceLimit()->u64 => Hardware.memoryShare(16 * 1024 * 1024_u64)

private struct FootnoteReader
{
    catalog:       FootnoteCatalog
    elements:      Array!{String}
    basePath:      string
    fileName:      string
    sourceChapter: u64
    spine:         [..] const Chapter
    htmlPaths:     [..] const String
    archive:       *const Archive.Zip
    verifiedBytes: u64
    depth:         u64
}

private impl FootnoteReader
{
    mtd marked(token: *const Package.Token)->bool
    {
        for value in [token.attribute("epub:type") orelse "", token.attribute("role") orelse ""]
        {
            for word in Tokenize.split(value, ' '_u8)
            {
                if word == "noteref" or word == "doc-noteref"
                {
                    return true
                }
            }
        }

        return false
    }

    mtd hasFragment(entry: *const Archive.ZipEntry, fragment: string)->bool
    {
        let footnoteTargetLimit = Hardware.memoryShare(4 * 1024 * 1024_u64)
        const FootnoteVerifyBudget = 32 * 1024 * 1024_u64
        if entry.uncompressedSize > footnoteTargetLimit or
           entry.uncompressedSize > FootnoteVerifyBudget - .verifiedBytes
        {
            return false
        }

        .verifiedBytes += entry.uncompressedSize
        var loadError: Swag.Error
        let bytes = catch Archive.Zip.loadEntry(.fileName, entry) into loadError orelse {}
        if loadError.value()
        {
            return false
        }

        var scan = Package.Scanner.create(cast(string, bytes.toSlice()))
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start and
               ((token.attribute("id") orelse "") == fragment or
                (token.attribute("xml:id") orelse "") == fragment) and
               .markedNote(ref token)
            {
                return true
            }
        }

        return false
    }

    mtd markedNote(token: *const Package.Token)->bool
    {
        for value in [token.attribute("epub:type") orelse "", token.attribute("role") orelse ""]
        {
            for word in Tokenize.split(value, ' '_u8)
            {
                if word == "footnote" or
                   word == "endnote" or
                   word == "doc-footnote" or
                   word == "doc-endnote"
                {
                    return true
                }
            }
        }

        return false
    }

    mtd add(href: string)
    {
        if .catalog.references.count >= FootnoteReferenceLimit
        {
            return
        }

        let target = NavigationEntry.resolve(.basePath, href)
        if target.path.isEmpty() or target.fragment.isEmpty()
        {
            return
        }

        for chapter in .spine where chapter.path == target.path
        {
            return
        }

        var isHtml = false
        for path in .htmlPaths where path == target.path
        {
            isHtml = true
            break
        }

        if not isHtml
        {
            return
        }

        let entry = .archive.tryFindEntry(target.path)
        if not entry
        {
            return
        }

        let archiveEntry = entry
        if archiveEntry.isDirectory or not .hasFragment(archiveEntry, target.fragment)
        {
            return
        }

        .catalog.references.add(FootnoteReference{.sourceChapter, target.path, target.fragment})
    }

    mtd start(token: *const Package.Token) fail
    {
        if .depth >= FootnoteDepthLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        .depth += 1
        .elements.add(token.name)
        if token.isElement("a") and .marked(token)
        {
            .add(token.attribute("href") orelse "")
        }
    }

    mtd end(token: *const Package.Token) fail
    {
        if not .depth or .elements.back() != token.name
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        discard .elements.popBack()
        .depth -= 1
    }
}

impl FootnoteCatalog
{
    // Collects only marked noterefs to existing non-spine XHTML resources.
    func parse(fileName, source, basePath: string, sourceChapter: u64, spine: [..] const Chapter, htmlPaths: [..] const String, archive: *const Archive.Zip)->FootnoteCatalog fail
    {
        if source.count > footnoteSourceLimit()
        {
            fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
        }

        var reader = FootnoteReader{basePath: basePath,
                                    fileName: fileName,
                                    sourceChapter: sourceChapter,
                                    spine: spine,
                                    htmlPaths: htmlPaths,
                                    archive: archive}
        var scan = Package.Scanner.create(source)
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
                continue
            }
        }

        if scan.damaged or reader.depth
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return #move reader.catalog
    }

    // Returns a note only when its referring chapter and exact destination both match.
    mtd const find(sourceChapter: u64, targetPath, targetFragment: string)->maybe *const FootnoteReference
    {
        for ref reference in .references
            where reference.sourceChapter == sourceChapter and
                  reference.targetPath == targetPath and
                  reference.targetFragment == targetFragment
        {
            return reference
        }

        return null
    }

    // Merges another per-chapter scan without exceeding the book-wide catalog limit.
    mtd append(other: [..] const FootnoteReference)
        where ends .references
    {
        for reference in other where .references.count < FootnoteReferenceLimit
        {
            .references.add(reference)
        }
    }
}
