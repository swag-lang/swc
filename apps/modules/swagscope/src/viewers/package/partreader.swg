#global internal
#global namespace Viewers.Package

using Core

// One safe, package-local OOXML relationship. External targets are never published.
struct Relationship
{
    id:       String
    path:     String
    kind:     String
    fragment: String
}

// One external OOXML relationship with an inert HTTP(S) target.
struct ExternalRelationship
{
    id:     String
    target: String
    kind:   String
}

// Borrows an archive for bounded XML and relationship reads during one document load.
struct PartReader
{
    fileName:        string
    archive:         *const Archive.Zip
    invalidMessage:  string
    tooLargeMessage: string
    opcNames:        bool
}

// Returns how large the main markup of a document may be: a share of the memory that is free now.
//
// Expanding one member is the cost that this bounds, so a long document opens wherever it fits.
func documentMarkupLimit()->u64
{
    let memory = Swag.availablePhysicalMemory()
    return memory.valid ? Math.clamp(memory.bytes / 4, 64 * 1024 * 1024_u64, 2 * 1024 * 1024 * 1024_u64) : 256 * 1024 * 1024_u64
}

// Checks the structure of one XML document without resolving external identifiers.
func validatePartXml(source, invalid, tooLarge: string, allowDocumentType = false) fail
{
    var scan = Scanner.create(source)
    scan.allowDocumentType = allowDocumentType
    var token:    Token
    var elements: Array!{string}
    var roots = 0_u32
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            scan.allowDocumentType = false
            if elements.isEmpty()
            {
                roots += 1
            }

            if not token.empty
            {
                elements.add(token.name)
            }

            if elements.count > 128
            {
                fail Errors.UnsupportedFormatError{tooLarge}
            }
        }
        else if token.kind == .End
        {
            if elements.isEmpty() or elements.back() != token.name
            {
                fail Errors.InvalidFormatError{invalid}
            }

            discard elements.popBack()
        }
        else if elements.isEmpty()
        {
            var outside = token.text
            outside.trim()
            if not outside.isEmpty()
            {
                fail Errors.InvalidFormatError{invalid}
            }
        }
    }

    if scan.damaged or not elements.isEmpty() or roots != 1
    {
        fail Errors.InvalidFormatError{invalid}
    }
}

// The markup of a part after its byte order mark.
private func withoutMark(bytes: [..] const u8)->string
{
    let marked = bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    return cast(string, marked ? bytes[3 to] : bytes)
}

impl PartReader
{
    mtd const tryFindEntry(path: string)->maybe *const Archive.ZipEntry
    {
        return .archive.tryFindEntry(path, acceptCaseVariant: .opcNames)
    }

    mtd const text(path: string, required = true, limit = 16 * 1024 * 1024_u64, allowDocumentType = false)->String fail
    {
        let source = try .rawText(path, required, limit)
        if source.count or required
        {
            try validatePartXml(source, .invalidMessage, .tooLargeMessage, allowDocumentType)
        }

        return source
    }

    // Reads one part without checking its structure. The caller validates it before trusting it.
    mtd const rawText(path: string, required: bool, limit: u64)->String fail
    {
        let entry = .tryFindEntry(path)
        if not entry
        {
            if required
            {
                fail Errors.InvalidFormatError{.invalidMessage}
            }

            return {}
        }

        if entry.uncompressedSize > limit
        {
            fail Errors.UnsupportedFormatError{.tooLargeMessage}
        }

        let bytes = try Archive.Zip.loadEntry(.fileName, entry)
        return withoutMark(bytes.toSlice())
    }

    // Reads the start of one markup part, up to `limit` bytes, without expanding the rest of a longer part.
    //
    // The start of a longer part ends between two tokens, with elements still open. Its structure is not checked.
    mtd const textStart(path: string, limit: u64)->String fail
    {
        let entry = .tryFindEntry(path)
        if not entry
        {
            fail Errors.InvalidFormatError{.invalidMessage}
        }

        if entry.uncompressedSize <= limit
        {
            return try .rawText(path, required: true, limit: limit)
        }

        let bytes  = try Archive.Zip.loadEntryStart(.fileName, entry, limit)
        let source = withoutMark(bytes.toSlice())

        // The last tag is left out with the text after it, since the limit can cut either.
        var end = source.count
        while end and source[end - 1] != '<'_u8
        {
            end -= 1
        }

        return source[until Math.max(end, 1) - 1]
    }

    mtd const relationships(part: string)->Array!{Relationship} fail
    {
        let directory = parentPath(part)
        let name      = Path.fileName(part) orelse ""
        let path      = Format.toString("%/_rels/%.rels", directory, name)
        let source    = try .text(path, required: false, limit: 1024 * 1024)
        var scan      = Scanner.create(source)
        var token:  Token
        var result: #returntype
        while scan.next(ref token)
        {
            if token.kind != .Start or
               not token.isElement("Relationship") or
               token.attribute("TargetMode") == "External"
            {
                continue
            }

            let id     = token.attribute("Id") orelse ""
            let target = token.attribute("Target") orelse ""
            let kind   = token.attribute("Type") orelse ""
            if not id.count or not target.count or not kind.count
            {
                fail Errors.InvalidFormatError{.invalidMessage}
            }

            let resolved = resolveRelationshipTarget(directory, target)
            if resolved.isEmpty()
            {
                fail Errors.InvalidFormatError{.invalidMessage}
            }

            let fragment = target[0] == '#'_u8 and Utf8.endsWith(kind, "/hyperlink") ? target[1 to] : ""
            result.add(Relationship{id, resolved, kind, fragment})
            if result.count > 4096
            {
                fail Errors.UnsupportedFormatError{.tooLargeMessage}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{.invalidMessage}
        }

        return result
    }

    // Reads external HTTP(S) relationships without resolving them as package paths.
    mtd const externalRelationships(part: string)->Array!{ExternalRelationship} fail
    {
        let directory = parentPath(part)
        let name      = Path.fileName(part) orelse ""
        let path      = Format.toString("%/_rels/%.rels", directory, name)
        if not .tryFindEntry(path)
        {
            return {}
        }

        let source  = try .text(path, limit: 1024 * 1024)
        var scan    = Scanner.create(source)
        var token:  Token
        var result: #returntype
        var ids:    Array!{String}
        var sawRoot = false
        var depth   = 0_u32
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if not sawRoot
                {
                    if not token.isElement("Relationships")
                    {
                        fail Errors.InvalidFormatError{.invalidMessage}
                    }

                    sawRoot = true
                }

                if depth == 1 and token.isElement("Relationship")
                {
                    let id     = token.attribute("Id") orelse ""
                    let target = token.attribute("Target") orelse ""
                    let kind   = token.attribute("Type") orelse ""
                    if not id.count
                    {
                        fail Errors.InvalidFormatError{.invalidMessage}
                    }

                    for seenId in ids where seenId.toString() == id
                    {
                        fail Errors.InvalidFormatError{.invalidMessage}
                    }

                    ids.add(id)
                    if ids.count > 4096
                    {
                        fail Errors.UnsupportedFormatError{.tooLargeMessage}
                    }

                    if token.attribute("TargetMode") == "External"
                    {
                        if not target.count or not kind.count
                        {
                            fail Errors.InvalidFormatError{.invalidMessage}
                        }

                        if safeExternalTarget(target)
                        {
                            result.add(ExternalRelationship{id, target, kind})
                        }
                    }
                }

                if not token.empty
                {
                    depth += 1
                }
            }
            else if token.kind == .End and depth
            {
                depth -= 1
            }
        }

        if scan.damaged or not sawRoot or depth
        {
            fail Errors.InvalidFormatError{.invalidMessage}
        }

        return result
    }
}

// Whether a link target is a plain web or mail address that the reader can hand to the browser.
func safeExternalTarget(target: string)->bool
{
    for value in cast([..] const u8, target)
    {
        if value <= 0x20_u8 or
           value == 0x7F_u8 or
           value == '\\'_u8 or
           value == '<'_u8 or
           value == '>'_u8 or
           value == '"'_u8
        {
            return false
        }
    }

    if Utf8.startsWith(target, "mailto:", .Latin1NoCase)
    {
        return safeMailtoTarget(target)
    }

    var schemeEnd: u64
    if Utf8.startsWith(target, "https://", .Latin1NoCase)
    {
        schemeEnd = 8
    }
    else if Utf8.startsWith(target, "http://", .Latin1NoCase)
    {
        schemeEnd = 7
    }
    else
    {
        return false
    }

    var authorityEnd = schemeEnd
    while authorityEnd < target.count and
          target[authorityEnd] != '/'_u8 and
          target[authorityEnd] != '?'_u8 and
          target[authorityEnd] != '#'_u8
    {
        authorityEnd += 1
    }

    if authorityEnd == schemeEnd
    {
        return false
    }

    for value in cast([..] const u8, target[schemeEnd until authorityEnd]) where value == '@'_u8
    {
        return false
    }

    return true
}

private func safeMailtoTarget(target: string)->bool
{
    let recipient = target[7 to]
    if recipient.count == 0
    {
        return false
    }

    var at = Swag.U64.Max
    for value, index in cast([..] const u8, recipient)
    {
        if value == '@'_u8
        {
            if at != Swag.U64.Max
            {
                return false
            }

            at = index
        }
        else if not ((value >= 'a'_u8 and value <= 'z'_u8) or
                     (value >= 'A'_u8 and value <= 'Z'_u8) or
                     (value >= '0'_u8 and value <= '9'_u8) or
                     value == '.'_u8 or
                     value == '_'_u8 or
                     value == '+'_u8 or
                     value == '-'_u8)
        {
            return false
        }
    }

    if at == Swag.U64.Max or at == 0 or at + 1 >= recipient.count
    {
        return false
    }

    let local  = recipient[0 until at]
    let domain = recipient[at + 1 to]
    if local[0] == '.'_u8 or
       local[local.count - 1] == '.'_u8 or
       domain[0] == '.'_u8 or
       domain[domain.count - 1] == '.'_u8 or
       Utf8.contains(recipient, "..")
    {
        return false
    }

    return true
}

func relationshipPath(relationships: [..] const Relationship, kind: string)->String
{
    for relationship in relationships where Utf8.endsWith(relationship.kind, kind)
    {
        return relationship.path
    }

    return {}
}
