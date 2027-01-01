#global private
#global #[Swag.StrictSafety]

using Core

// Tokens exclude separators, spaces, controls and non-ASCII bytes.
#test
{
    for text in ["GET", "X-Name", "a!#$%&'*+-.^_`|~9"]
    {
        Swag.require(Http.isToken(text))
    }

    for text in ["", "a b", "a:b", "a\t", "(x)", "é"]
    {
        Swag.require(not Http.isToken(text))
    }
}

// List tokens match whole items without regard to case or surrounding blanks.
#test
{
    Swag.require(Http.listContains("keep-alive,\t Upgrade ", "upgrade"))
    Swag.require(Http.listContains("close", "Close"))
    Swag.require(not Http.listContains("upgrades, up", "upgrade"))
    Swag.require(not Http.listContains("", "upgrade"))
}

// A field is cut at its first colon and its value loses only spaces and tabs.
#test
{
    let field = Http.splitField("Host: \t[::1]:80 \t")
    Swag.require(field.name == "Host" and field.value == "[::1]:80")
    Swag.require(Http.splitField("Empty:").value.count == 0)
    Swag.require(Http.splitField("no colon").name.count == 0)
}

// Request targets are absolute, ASCII and have complete percent escapes.
#test
{
    for path in ["/", "/a%2Fb?c=d&e", "/~x/:@!$'()*+,;="]
    {
        Swag.require(Http.isRequestTarget(path))
    }

    for path in ["", "a", "/a b", "/a#b", "/%", "/%2", "/%2g", "/é", "/\"x\""]
    {
        Swag.require(not Http.isRequestTarget(path))
    }
}

func parseHeaders(response: *Http.Response, lines: [..] const string)->Http.HeaderLineResult
{
    var parser: Http.ResponseHeaderParser
    for line in lines
    {
        let result = parser.addLine(response, line)
        if result != .Accepted
        {
            return result
        }
    }

    return .Accepted
}

// Only the headers of the final response are kept, and folded lines extend the previous value.
#test
{
    var response: Http.Response
    let lines = ["HTTP/1.1 302 Found\r\n", "Location: /old\r\n", "\r\n",
                 "HTTP/1.1 200 OK\r\n", "X-Long: first\r\n", "\t second \r\n", "location: /new\r\n",
                 "Location: /ignored\r\n", "\r\n", "X-Trailer: dropped\r\n"]
    Swag.require(parseHeaders(ref response, lines) == .Accepted)
    expect Http.resolveLocation(ref response)
    Swag.require(response.headers.count == 3)
    Swag.require(response.headers[0].value == "first second")
    Swag.require(response.location == "/new")
}

// Invalid lines and headers over the size limit are told apart.
#test
{
    for line in ["no colon\r\n", ": value\r\n", "Bad Name: x\r\n", "X: a\x01b\r\n", " folded first\r\n"]
    {
        var response: Http.Response
        Swag.require(parseHeaders(ref response, ["HTTP/1.1 200 OK\r\n", line]) == .Malformed)
    }

    var folded: Http.Response
    Swag.require(parseHeaders(ref folded, ["HTTP/1.1 200 OK\r\n", "X: value\r\n", " continuation\x01\r\n"]) == .Malformed)

    var response: Http.Response
    var bytes:    Array!{u8}
    bytes.resize(Http.MaxLocationBytes + 1)
    Slice.fill(bytes.toSlice(), 'x')
    let location = Format.toString("Location: %\r\n", cast(string, bytes.toSlice()))
    Swag.require(parseHeaders(ref response, ["HTTP/1.1 200 OK\r\n", location.toString()]) == .Accepted)
    requireError(try Http.resolveLocation(ref response), Errors.OverflowError)

    bytes.resize(Http.MaxResponseHeaderBytes)
    Swag.require(parseHeaders(ref response, ["HTTP/1.1 200 OK\r\n", cast(string, bytes.toSlice())]) == .Overflow)
}
