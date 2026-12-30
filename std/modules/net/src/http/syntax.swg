#global internal
#global namespace Http
#global #[Swag.StrictSafety]

using Core

// The HTTP message grammar shared by the client, the server and the WebSocket upgrade.

// A header or trailer line cut at its colon; `name` is empty when the line has no valid cut.
struct FieldLine
{
    name:  string
    value: string
}

// Returns whether `text` is an RFC 9110 token, as method and field names must be.
func isToken(text: string)->bool
{
    for byte in text where not Latin1.isAsciiLetterOrDigit(byte) and not Utf8.contains("!#$%&'*+-.^_`|~", byte)
    {
        return false
    }

    return text.count != 0
}

// Returns whether `text` holds an ASCII control byte, optionally tolerating the tab that field values may contain.
func hasControlByte(text: string, allowTab = false)->bool
{
    for byte in text where (byte < ' ' or byte == 0x7F) and not (allowTab and byte == '\t')
    {
        return true
    }

    return false
}

// Field names and list tokens compare without regard to case.
func isSameName(name, expected: string)->bool
{
    return Utf8.compare(name, expected, .Latin1NoCase) == 0
}

// Returns whether the comma-separated list `value` contains `token`.
func listContains(value, token: string)->bool
{
    var rest = value
    for
    {
        let comma = Utf8.indexOf(rest, ',')
        let item  = comma == Swag.U64.Max ? rest : rest[until comma]
        if isSameName(trimBlanks(item), token)
        {
            return true
        }

        if comma == Swag.U64.Max
        {
            return false
        }

        rest = rest[comma + 1 to]
    }
}

// Removes the spaces and tabs around a field value.
func trimBlanks(text: string)->string
{
    var start: u64
    var end = text.count
    while start < end and (text[start] == ' ' or text[start] == '\t')
    {
        start += 1
    }

    while end > start and (text[end - 1] == ' ' or text[end - 1] == '\t')
    {
        end -= 1
    }

    return text[start until end]
}

// Cuts a header line into its name and trimmed value, without checking their bytes.
func splitField(line: string)->FieldLine
{
    let colon = Utf8.indexOf(line, ':')
    if colon == Swag.U64.Max
    {
        return {name: "", value: ""}
    }

    return {name: line[until colon], value: trimBlanks(line[colon + 1 to])}
}

// Returns whether `text` has only the ASCII bytes of a URI path, query or fragment, with complete percent escapes.
func isUriText(text: string)->bool
{
    var index: u64
    while index < text.count
    {
        let byte = text[index]
        if byte == '%'
        {
            if text.count - index < 3 or
               not Latin1.isHexDigit(text[index + 1]) or
               not Latin1.isHexDigit(text[index + 2])
            {
                return false
            }

            index += 3
            continue
        }

        if not Latin1.isAsciiLetterOrDigit(byte) and not Utf8.contains("-._~:/?@!$&'()*+,;=", byte)
        {
            return false
        }

        index += 1
    }

    return true
}

// Returns whether `path` can be sent as an origin-form request target.
func isRequestTarget(path: string)->bool => path.count != 0 and path[0] == '/' and isUriText(path)

// Writes a host as a URL authority does, with brackets around an IPv6 address.
func authorityHost(host: string)->String
{
    return Utf8.contains(host, ':'_u8) ? Format.toString("[%]", host) : String.from(host)
}

// Returns the name of a method as the request line writes it.
func methodName(method: Method)->string
{
    switch #complete method
    {
    case .Get:     return "GET"
    case .Head:    return "HEAD"
    case .Post:    return "POST"
    case .Put:     return "PUT"
    case .Patch:   return "PATCH"
    case .Delete:  return "DELETE"
    case .Options: return "OPTIONS"
    }
}

// Returns whether a header carries a value meant for the origin that its caller chose, which a
// redirect must not take to another one.
func isOriginBound(name: string)->bool
{
    return isSameName(name, "host") or
           isSameName(name, "authorization") or
           isSameName(name, "cookie") or
           isSameName(name, "proxy-authorization")
}

// Returns whether a header describes a request body, and goes away with it.
func isBodyField(name: string)->bool
{
    return Utf8.startsWith(name, "content-", .Latin1NoCase) or isSameName(name, "transfer-encoding")
}

// Returns the method of the request that follows a redirect of status `status`.
func redirectedMethod(status: u32, method: Method)->Method
{
    if (status == 303 and method != .Head) or ((status == 301 or status == 302) and method == .Post)
    {
        return .Get
    }

    return method
}

// Returns whether a client goes on from a response, rather than handing it to its caller.
//
// A streamed request body cannot be sent twice, so a redirect that keeps it is not followed.
func isFollowedRedirect(status: u32, response: *const Response, method: Method, streamed: bool)->bool
{
    switch status
    {
    case 301, 302, 303, 307, 308:
        return response.header("location").count != 0 and
               not (streamed and redirectedMethod(status, method) == method)
    }

    return false
}
