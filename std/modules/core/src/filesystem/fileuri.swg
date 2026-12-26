#global public
#global namespace Path
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core.Errors

// Returns the `file:` URI of an absolute path, with every byte outside the unreserved set
// percent-encoded.
//
// A Windows drive path gives `file:///C:/...` and a share gives `file://server/...`. The path is
// not made absolute: pass the result of [[Core.Path.absolute]] for a relative one.
func toFileUri(path: string)->String
{
    var normal = String.from(path)
    if WINDOWS
    {
        normal.replace("\\", "/")
    }

    var text   = normal.toString()
    var result = String.from("file://")
    if Utf8.startsWith(text, "//")
    {
        text = text[2 to]
    }
    else if hasDriveLetter(text)
    {
        result += "/"
    }

    result += Percent.encode(cast([..] const u8, text), "/:").toString()
    return result
}

// Writes to `result` the path that a `file:` URI names, with `/` separators. Returns false, with
// `result` empty, for another scheme or a URI that names no usable path.
//
// The authority must be empty or `localhost`, unless `allowHost` is true: another host then names
// a share, `//host/path`. A decoded NUL, bytes that are not UTF-8 and a malformed percent escape
// are refused. `lenient` accepts what some document writers produce: a `%` that starts no escape,
// and a relative path written where the authority goes, as in `file://./image.png`.
func fromFileUri(result: *String, uri: string, allowHost = false, lenient = false)->bool
    where ends result
{
    result.clear()
    const Scheme = "file:"
    if not Utf8.startsWith(uri, Scheme, .Latin1NoCase)
    {
        return false
    }

    var rest = uri[Scheme.count to]
    var host = ""
    if Utf8.startsWith(rest, "//")
    {
        rest = rest[2 to]
        let slash     = Math.min(Utf8.indexOf(rest, '/'_rune), rest.count)
        let authority = rest[until slash]

        // A drive or a dot written as the authority starts the path.
        if not (hasDriveLetter(authority) or (lenient and (authority == "." or authority == "..")))
        {
            host = authority
            rest = rest[slash to]
        }
    }

    let bytes = catch Percent.decode(rest, lenient) { return false }
    if not bytes.count or not Utf8.isValid(bytes.toSlice()) or Slice.contains(bytes.toSlice(), 0_u8)
    {
        return false
    }

    var path = cast(string, bytes.toSlice())
    if not lenient and path[0] != '/' and not hasDriveLetter(path)
    {
        return false
    }

    // A drive letter follows the slash of a Windows path.
    if path[0] == '/' and hasDriveLetter(path[1 to])
    {
        path = path[1 to]
    }

    if host.count and Utf8.compare(host, "localhost", .Latin1NoCase) != 0
    {
        if not allowHost
        {
            return false
        }

        result.append("//")
        result.append(host)
    }

    result.append(path)
    return true
}

private func hasDriveLetter(path: string)->bool => path.count >= 2 and Latin1.isLetter(path[0]) and path[1] == ':'
