#global public
#global namespace Url
#global #[Swag.StrictSafety]

using Core

// A URI reference cut into its RFC 3986 components, each kept exactly as it was encoded.
//
// A reference without a scheme is relative and gets its meaning from [[Net.Url.Reference.resolve]].
// The `has` fields separate an empty component from an absent one.
struct Reference
{
    public
    {
        scheme:       String     // Scheme as written, without `:`; empty for a relative reference.
        authority:    String     // User information, host and port, without the leading `//`.
        path:         String     // Path, which may be empty or relative.
        query:        String     // Query, without `?`.
        fragment:     String     // Fragment, without `#`.
        hasAuthority: bool       // True when the reference has a `//` authority, even an empty one.
        hasQuery:     bool       // True when the reference has a `?`, even with nothing after it.
        hasFragment:  bool       // True when the reference has a `#`, even with nothing after it.
    }
}

impl Reference
{
    // Writes the components back with their delimiters.
    //
    // A path that starts with `//` without an authority is written after `/.`, which names the
    // same target: alone, it would read back as an authority.
    mtd const toString()->String
    {
        var result: #returntype
        if not .scheme.isEmpty()
        {
            result += .scheme
            result += ":"
        }

        if .hasAuthority
        {
            result += "//"
            result += .authority
        }
        else if Utf8.startsWith(.path, "//")
        {
            result += "/."
        }

        result += .path
        if .hasQuery
        {
            result += "?"
            result += .query
        }

        if .hasFragment
        {
            result += "#"
            result += .fragment
        }

        return result
    }

    // Returns the target that `reference` names when it is met in the document at this URI.
    //
    // This applies the strict RFC 3986 algorithm, including the removal of `.` and `..` segments.
    // This value is the base: it should have a scheme, or the result stays relative.
    mtd const resolve(reference: Reference)->Reference
    {
        var result = reference
        if not reference.scheme.isEmpty()
        {
            result.path = removeDotSegments(reference.path)
            return result
        }

        result.scheme = .scheme
        if reference.hasAuthority
        {
            result.path = removeDotSegments(reference.path)
            return result
        }

        result.authority    = .authority
        result.hasAuthority = .hasAuthority
        if reference.path.isEmpty()
        {
            result.path = .path
            if not reference.hasQuery
            {
                result.query    = .query
                result.hasQuery = .hasQuery
            }
        }
        else if reference.path[0] == '/'
        {
            result.path = removeDotSegments(reference.path)
        }
        else
        {
            let merged = .merge(reference.path)
            result.path = removeDotSegments(merged)
        }

        return result
    }

    // Puts a relative path in the place of the last segment of this path.
    private mtd const merge(path: string)->String
    {
        if .hasAuthority and .path.isEmpty()
        {
            return Format.toString("/%", path)
        }

        let base   = .path.toString()
        let slash  = Utf8.lastIndexOf(base, '/')
        var result = slash == Swag.U64.Max ? String{} : String.from(base[until slash + 1])
        result += path
        return result
    }
}

// Cuts a URI or a relative reference into its components.
//
// The text must already be a valid URI reference: ASCII, with complete percent escapes and no
// space. Brackets are accepted in the authority only, and `#` only once. Fails with
// [[Core.Errors.InvalidFormatError]] otherwise. Pass text typed by a person or found in a
// document through [[Net.Url.escape]] first.
func parseReference(text: string)->Reference fail
{
    var result: #returntype
    var rest = text

    let hash = Utf8.indexOf(rest, '#')
    if hash != Swag.U64.Max
    {
        result.hasFragment = true
        result.fragment    = String.from(rest[hash + 1 to])
        rest = rest[until hash]
    }

    let question = Utf8.indexOf(rest, '?')
    if question != Swag.U64.Max
    {
        result.hasQuery = true
        result.query    = String.from(rest[question + 1 to])
        rest            = rest[until question]
    }

    // A colon before the first slash ends a scheme: a relative path cannot hold one there.
    let colon = Utf8.indexOf(rest, ':')
    let slash = Utf8.indexOf(rest, '/')
    if colon != Swag.U64.Max and (slash == Swag.U64.Max or colon < slash)
    {
        if not isScheme(rest[until colon])
        {
            fail Errors.InvalidFormatError{}
        }

        result.scheme = String.from(rest[until colon])
        rest = rest[colon + 1 to]
    }

    if Utf8.startsWith(rest, "//")
    {
        rest = rest[2 to]
        let end = Utf8.indexOf(rest, '/')
        result.hasAuthority = true
        result.authority    = String.from(end == Swag.U64.Max ? rest : rest[until end])
        rest = end == Swag.U64.Max ? "" : rest[end to]
    }

    result.path = String.from(rest)
    if not Http.isUriText(result.path) or
       not Http.isUriText(result.query) or
       not Http.isUriText(result.fragment) or
       not isAuthorityText(result.authority)
    {
        fail Errors.InvalidFormatError{}
    }

    return result
}

// Resolves `reference` against the absolute URI `base` and returns the target as text.
//
// Both must satisfy [[Net.Url.parseReference]], and `base` must have a scheme.
func resolve(base, reference: string)->String fail
{
    let origin = try parseReference(base)
    if origin.scheme.isEmpty()
    {
        fail Errors.InvalidFormatError{}
    }

    let relative = try parseReference(reference)
    let target   = origin.resolve(relative)
    return target.toString()
}

// Percent-encodes the bytes that a URI reference cannot hold, and keeps everything else.
//
// Spaces, control characters, non-ASCII UTF-8 bytes, a `%` that starts no escape, brackets
// outside the authority and every `#` after the first one are encoded. Existing escapes and
// delimiters are preserved, so escaping twice changes nothing. A non-ASCII host name stays
// unusable for a request: internationalized domain names are not converted.
func escape(text: string)->String
{
    const Hex = "0123456789ABCDEF"
    var result: #returntype
    var sawFragment = false
    let authority   = authorityRange(text)
    for index in text.count
    {
        let byte = text[index]
        var keep = Latin1.isAsciiLetterOrDigit(byte) or Utf8.contains("-._~:/?@!$&'()*+,;=", byte)
        if byte == '%'
        {
            keep = text.count - index >= 3 and
                   Latin1.isHexDigit(text[index + 1]) and
                   Latin1.isHexDigit(text[index + 2])
        }
        else if byte == '#'
        {
            keep        = not sawFragment
            sawFragment = true
        }
        else if byte == '[' or byte == ']'
        {
            keep = index >= authority.start and index < authority.end
        }

        if keep
        {
            result.append(byte)
        }
        else
        {
            result.append('%'_u8)
            result.append(Hex[byte >> 4])
            result.append(Hex[byte & 15])
        }
    }

    return result
}

// Returns the bytes of the authority of `text`, which are none without a `//`.
private func authorityRange(text: string)->struct { start: u64, end: u64 }
{
    var start = Utf8.indexOf(text, "//")
    if start == Swag.U64.Max or (start != 0 and (text[start - 1] != ':' or not isScheme(text[until start - 1])))
    {
        return {0, 0}
    }

    start += 2
    var end = start
    while end < text.count and text[end] != '/' and text[end] != '?' and text[end] != '#'
    {
        end += 1
    }

    return {start, end}
}

private func isScheme(text: string)->bool
{
    if text.count == 0 or not Latin1.isLetter(text[0])
    {
        return false
    }

    for byte in text where not Latin1.isAsciiLetterOrDigit(byte) and byte != '+' and byte != '-' and byte != '.'
    {
        return false
    }

    return true
}

private func isAuthorityText(text: string)->bool
{
    var rest = String.from(text)
    rest.replace("[", "")
    rest.replace("]", "")
    return Http.isUriText(rest)
}

// Removes the `.` and `..` segments of a path, as section 5.2.4 of RFC 3986 does.
private func removeDotSegments(path: string)->String
{
    var result:   #returntype
    var segments: Array!{string}
    var rooted = path.count != 0 and path[0] == '/'
    var rest   = rooted ? path[1 to] : path
    var folder = false     // The last segment names a folder, so the result ends with a slash.
    for
    {
        let slash   = Utf8.indexOf(rest, '/')
        let segment = slash == Swag.U64.Max ? rest : rest[until slash]
        folder = segment == "." or segment == ".."
        if segment == ".."
        {
            if segments.count != 0
            {
                segments.removeBack()

                // RFC 3986 retains the slash that followed the removed first segment.
                if segments.count == 0
                {
                    rooted = true
                }
            }
        }
        else if segment != "."
        {
            segments.add(segment)
        }

        if slash == Swag.U64.Max
        {
            break
        }

        rest = rest[slash + 1 to]
    }

    if rooted
    {
        result += "/"
    }

    for segment, index in segments
    {
        if index != 0
        {
            result += "/"
        }

        result += segment
    }

    if folder and segments.count != 0
    {
        result += "/"
    }

    return result
}
