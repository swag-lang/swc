#global public
#global namespace Http
#global #[Swag.StrictSafety]

using Core

// The media type and character set that a `Content-Type` value declares.
struct ContentType
{
    public
    {
        mediaType: String     // Lowercase `type/subtype`; empty when the value names none.
        charset:   String     // Lowercase `charset` parameter; empty when the value has none.
    }
}

// Reads the media type and the `charset` parameter of a `Content-Type` value.
//
// Malformed parts are left out rather than reported, because a peer's header is only a hint.
// A quoted charset may escape characters; its decoded value must be a token. Other parameters
// are ignored.
func parseContentType(value: string)->ContentType
{
    var result: #returntype
    let end   = parameterEnd(value)
    let media = trimBlanks(value[until end])
    let slash = Utf8.indexOf(media, '/')
    if slash != Swag.U64.Max and isToken(media[until slash]) and isToken(media[slash + 1 to])
    {
        result.mediaType = String.toLower(media)
    }

    var rest = value[end to]
    while rest.count != 0
    {
        rest = rest[1 to]
        let next      = parameterEnd(rest)
        let parameter = trimBlanks(rest[until next])
        rest = rest[next to]

        let equal = Utf8.indexOf(parameter, '=')
        if equal == Swag.U64.Max or not isSameName(parameter[until equal], "charset")
        {
            continue
        }

        let charset = parameter[equal + 1 to]
        if charset.count >= 2 and charset[0] == '"' and charset[charset.count - 1] == '"'
        {
            let quoted = charset[1 until charset.count - 1]
            if not Utf8.contains(quoted, '\\'_u8)
            {
                if isToken(quoted)
                {
                    result.charset = String.toLower(quoted)
                    break
                }

                continue
            }

            var decoded: String
            var index    = 0_u64
            var complete = true
            while index < quoted.count
            {
                if quoted[index] == '\\'
                {
                    index += 1
                    if index == quoted.count
                    {
                        complete = false
                        break
                    }
                }

                decoded.append(quoted[index])
                index += 1
            }

            if complete and isToken(decoded.toString())
            {
                result.charset = String.toLower(decoded.toString())
                break
            }

            continue
        }

        if isToken(charset)
        {
            result.charset = String.toLower(charset)
            break
        }
    }

    return result
}

impl Response
{
    // Returns the value of the first header named `name`, without regard to case, or an empty string.
    //
    // The result borrows this response.
    mtd const header(name: string)->string
        where result from me
    {
        for ref header in .headers where isSameName(header.name.toString(), name)
        {
            return header.value.toString()
        }

        return ""
    }
}

// The codings that [[Net.Http.decodeBody]] reads, as `Accept-Encoding` announces them.
internal const AcceptedEncodings = "gzip, deflate, br, zstd"

// Replaces a compressed body with its content, as the `Content-Encoding` headers describe it.
//
// The gzip, deflate (with or without its zlib wrapper), Brotli and Zstandard codings are read,
// in the reverse of the order they were applied. `maxBytes` bounds the result of each of them.
// On success the `Content-Encoding` and `Content-Length` headers are removed, since they no
// longer describe the body. An empty body is left untouched, as for a `HEAD` response.
//
// An unknown coding fails with [[Core.Errors.UnsupportedFormatError]], damaged data with
// [[Core.Errors.InvalidFormatError]]; output beyond the limit fails with one of the two. The
// response is unchanged after a failure.
func decodeBody(response: *Response, maxBytes: u64) fail
    where ends response.headers
    where ends response.body
{
    var codings: Array!{String}
    for ref header in response.headers where isSameName(header.name.toString(), "content-encoding")
    {
        var rest = header.value.toString()
        for
        {
            let comma  = Utf8.indexOf(rest, ',')
            let coding = trimBlanks(comma == Swag.U64.Max ? rest : rest[until comma])
            if coding.count != 0 and not isSameName(coding, "identity")
            {
                codings.add(String.toLower(coding))
            }

            if comma == Swag.U64.Max
            {
                break
            }

            rest = rest[comma + 1 to]
        }
    }

    if codings.isEmpty() or response.body.isEmpty()
    {
        return
    }

    // The last coding applied is the first to undo.
    var body = try decodeCoding(codings.back().toString(), response.body.toSlice(), maxBytes)
    codings.removeBack()
    for coding in codings.reversed()
    {
        body = try decodeCoding(coding.toString(), body.toSlice(), maxBytes)
    }

    response.body = #move body
    var index = response.headers.count
    while index > 0
    {
        index -= 1
        let name = response.headers[index].name.toString()
        if isSameName(name, "content-encoding") or isSameName(name, "content-length")
        {
            response.headers.removeAtOrdered(index)
        }
    }
}

private func decodeCoding(coding: string, bytes: [..] const u8, maxBytes: u64)->Array!{u8} fail
{
    switch coding
    {
    case "gzip", "x-gzip":
        var codec: Compress.Gzip
        return try codec.decompress(bytes, maxOutputSize: maxBytes)

    case "deflate":

        // Some servers send the Deflate data without the zlib header that the coding requires.
        if bytes.count >= 2 and
           bytes[0] & 0x0F == 8 and
           ((cast(u32, bytes[0]) << 8) | bytes[1]) % 31 == 0
        {
            var codec: Compress.ZLib
            return try codec.decompress(bytes, maxOutputSize: maxBytes)
        }

        var inflater: Compress.Inflate
        var result:   Array!{u8}
        try inflater.decompress(ref result, bytes, maxOutputSize: maxBytes)
        return result

    case "br":
        return try Compress.Brotli.decompress(bytes, maxBytes)

    case "zstd":
        return try Compress.Zstd.decompress(bytes, maxBytes)
    }

    fail Errors.UnsupportedFormatError{"unsupported HTTP content coding"}
}

// Returns where the parameter that starts `value` ends: the next `;` outside quotes.
private func parameterEnd(value: string)->u64
{
    var quoted  = false
    var escaped = false
    for index in value.count
    {
        if quoted and escaped
        {
            escaped = false
            continue
        }

        if quoted and value[index] == '\\'
        {
            escaped = true
            continue
        }

        switch value[index]
        {
        case '"': quoted = not quoted
        case ';' where not quoted: return index
        }
    }

    return value.count
}
