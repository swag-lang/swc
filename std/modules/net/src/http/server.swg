#global #[Swag.StrictSafety]
#global public
#global namespace Http

using Core

// Bounds one HTTP server connection's request headers and decoded body.
struct ServerOptions
{
    public
    {
        maxHeaderBytes: u64 = 64 * 1024           // Maximum request line, header fields, and trailers.
        maxBodyBytes:   u64 = 4 * 1024 * 1024     // Maximum decoded request body.
        maxRequestsPerConnection: u32 = 1         // Maximum requests served on one connection; values above one require an idle timeout.
        idleTimeoutMs:  u32     // Maximum time for each blocking read in milliseconds; zero disables it.
    }
}

// One request header field, owned by its request.
struct ServerHeader
{
    public
    {
        name:  String     // Owned field name.
        value: String     // Owned field value.
    }
}

// A parsed HTTP/1.0 or HTTP/1.1 request whose headers and bounded body are owned by the value.
struct ServerRequest
{
    public
    {
        method:  String         // Request method token.
        target:  String         // Origin-form request target.
        version: String         // `HTTP/1.0` or `HTTP/1.1`.
        headers: Array!{ServerHeader}     // Request headers in wire order.
        body:    Array!{u8}     // Request body after Content-Length or chunked decoding.
    }
}

// Owns a blocking HTTP listener with bounded per-connection request policies.
#[Swag.NoCopy]
struct Server
{
    listener: TcpListener
    options:  ServerOptions
}

// Owns one HTTP connection; its request limit and idle timeout come from its server.
#[Swag.NoCopy]
struct ServerConnection
{
    stream:                TcpStream
    options:               ServerOptions
    responseStarted:       bool
    responseFinished:      bool
    reader:                MessageReader
    private requestMethod: String
    requestsServed:        u32
    requestPending:        bool
    requestKeepAlive:      bool
    responseHasNoChunks:   bool     // The peer of a streamed response reads HTTP/1.0, which has no chunks.
}

private func reasonPhrase(status: u32)->string
{
    switch status
    {
    case 200: return "OK"
    case 201: return "Created"
    case 204: return "No Content"
    case 301: return "Moved Permanently"
    case 302: return "Found"
    case 304: return "Not Modified"
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    case 405: return "Method Not Allowed"
    case 413: return "Payload Too Large"
    case 415: return "Unsupported Media Type"
    case 426: return "Upgrade Required"
    case 500: return "Internal Server Error"
    case 501: return "Not Implemented"
    case 503: return "Service Unavailable"
    default:  return "Response"
    }
}

// What the header fields of a request say about its body and its connection.
private struct RequestFraming
{
    hasContentLength: bool
    contentLength:    u64
    isChunked:        bool
    hostCount:        u32
    hasEmptyHost:     bool
    asksClose:        bool
    asksKeepAlive:    bool
}

private impl RequestFraming
{
    mtd addField(name, value: string) fail
    {
        if isSameName(name, "content-length")
        {
            // StrConv also reads prefixed bases, which another HTTP peer would refuse or read as zero.
            for byte in value where not Latin1.isDigit(byte)
            {
                fail Errors.InvalidFormatError{"invalid HTTP Content-Length"}
            }

            let length = catch StrConv.toU64(value) { fail Errors.InvalidFormatError{"invalid HTTP Content-Length"} }
            if .hasContentLength and length != .contentLength
            {
                fail Errors.InvalidFormatError{"conflicting HTTP Content-Length fields"}
            }

            .hasContentLength = true
            .contentLength    = length
        }
        else if isSameName(name, "transfer-encoding")
        {
            if .isChunked or not isSameName(value, "chunked")
            {
                fail Errors.InvalidFormatError{"unsupported HTTP Transfer-Encoding"}
            }

            .isChunked = true
        }
        else if isSameName(name, "host")
        {
            .hostCount    += 1
            .hasEmptyHost = value.count == 0
        }
        else if isSameName(name, "connection")
        {
            .asksClose     = .asksClose or listContains(value, "close")
            .asksKeepAlive = .asksKeepAlive or listContains(value, "keep-alive")
        }
    }
}

// Returns whether responses with this status never carry a body.
private func isBodiless(status: u32)->bool => status == 204 or status == 205 or status == 304

impl Server
{
    // Binds a blocking HTTP listener for IPv4 or IPv6 requests.
    //
    // Connections serve one request by default. A larger request limit requires a nonzero
    // `idleTimeoutMs`, which bounds each blocking read while parsing requests.
    func listen(endpoint: SocketEndpoint, options: ServerOptions = {})->Server fail
    {
        if options.maxHeaderBytes < 16 or
           options.maxRequestsPerConnection == 0 or
           (options.maxRequestsPerConnection > 1 and options.idleTimeoutMs == 0)
        {
            fail Errors.BadParameterError{}
        }

        var listener = try TcpListener.listen(endpoint)
        return {listener: #move listener, options: options}
    }

    // Binds an IPv4 HTTP listener.
    func listen(endpoint: Endpoint, options: ServerOptions = {})->Server fail
    {
        return try .listen(endpoint.toSocketEndpoint(), options)
    }

    // Returns the bound local IPv4 or IPv6 address and port.
    mtd localAddress()->SocketEndpoint fail => try .listener.localAddress()

    // Closes the listener; connections already accepted remain owned by callers.
    //
    // A call to `accept` already blocked on another thread is not guaranteed to wake. Coordinate
    // shutdown with accept callers before closing the server.
    mtd close()->void => .listener.close()

    // Blocks until a peer connects and returns an independently owned connection.
    mtd accept()->ServerConnection fail
    {
        var stream = try .listener.accept()
        if .options.idleTimeoutMs
        {
            try stream.setReadTimeout(.options.idleTimeoutMs)
        }

        return {stream: #move stream, options: .options}
    }
}

impl ServerConnection
{
    // Closes the connection; repeated calls do nothing.
    mtd close()->void => .stream.close()

    // Closes the connection when this owner is dropped.
    mtd opDrop() { .close() }

    private mtd readExact(buffer: [..] u8) fail
    {
        if not try .reader.readExact(ref .stream, buffer)
        {
            fail Errors.InvalidFormatError{"HTTP request body ended early"}
        }
    }

    // Reads one line that counts against the header limit, of which `headerBytes` is already used.
    private mtd readHeaderLine(headerBytes: *u64, maxLineBytes = Swag.U64.Max)->String fail
    {
        var line: String
        let remaining = .options.maxHeaderBytes - deref headerBytes
        if not try .reader.readLine(ref .stream, Math.min(remaining, maxLineBytes), ref line)
        {
            fail Errors.InvalidFormatError{"unexpected end of HTTP request"}
        }

        deref headerBytes += line.count + 2
        if deref headerBytes > .options.maxHeaderBytes
        {
            fail Errors.OverflowError{"HTTP headers exceed the configured limit"}
        }

        return line
    }

    private mtd readRequestLine(request: *ServerRequest, headerBytes: *u64) fail
    {
        let line        = try .readHeaderLine(headerBytes)
        let firstSpace  = Utf8.indexOf(line, ' ')
        let secondSpace = firstSpace == Swag.U64.Max ? firstSpace : Utf8.indexOf(line, ' ', firstSpace + 1)
        if secondSpace == Swag.U64.Max
        {
            fail Errors.InvalidFormatError{"invalid HTTP request line"}
        }

        let method  = line[until firstSpace]
        let target  = line[firstSpace + 1 until secondSpace]
        let version = line[secondSpace + 1 to]
        if not isToken(method)
        {
            fail Errors.InvalidFormatError{"invalid HTTP method"}
        }

        if not isRequestTarget(target)
        {
            fail Errors.InvalidFormatError{"invalid or unsupported HTTP request target"}
        }

        if version != "HTTP/1.0" and version != "HTTP/1.1"
        {
            fail Errors.InvalidFormatError{"unsupported HTTP version"}
        }

        request.method  = String.from(method)
        request.target  = String.from(target)
        request.version = String.from(version)
    }

    private mtd readHeaders(request: *ServerRequest, headerBytes: *u64)->RequestFraming fail
    {
        var framing: RequestFraming
        for
        {
            let line = try .readHeaderLine(headerBytes)
            if line.isEmpty()
            {
                return framing
            }

            // The name check also refuses obsolete folded lines, which start with a blank.
            let field = splitField(line.toString())
            if not isToken(field.name)
            {
                fail Errors.InvalidFormatError{"invalid HTTP header field"}
            }

            try framing.addField(field.name, field.value)
            request.headers.add({name: String.from(field.name), value: String.from(field.value)})
        }
    }

    // Reads the fields that may follow a chunked body, checks them and drops them.
    private mtd skipTrailers(headerBytes: *u64) fail
    {
        for
        {
            let line = try .readHeaderLine(headerBytes)
            if line.isEmpty()
            {
                return
            }

            let field = splitField(line.toString())
            if not isToken(field.name)
            {
                fail Errors.InvalidFormatError{"invalid HTTP trailer field"}
            }

            if isSameName(field.name, "content-length") or
               isSameName(field.name, "transfer-encoding") or
               isSameName(field.name, "host")
            {
                fail Errors.InvalidFormatError{"forbidden HTTP trailer field"}
            }
        }
    }

    private mtd readChunkedBody(request: *ServerRequest, headerBytes: *u64) fail
    {
        const MaxChunkLineBytes = 128_u64
        for
        {
            let line       = try .readHeaderLine(headerBytes, MaxChunkLineBytes)
            let extension  = Utf8.indexOf(line, ';')
            let sizeText   = extension == Swag.U64.Max ? line.toString() : line[until extension]
            let parsedSize = catch StrConv.parseX64(sizeText) { fail Errors.InvalidFormatError{"invalid HTTP chunk size"} }
            if parsedSize.ovf or parsedSize.eat != sizeText.count
            {
                fail Errors.InvalidFormatError{"invalid HTTP chunk size"}
            }

            let size = parsedSize.value
            if size == 0
            {
                try .skipTrailers(headerBytes)
                return
            }

            let start = request.body.count
            if size > .options.maxBodyBytes - start
            {
                fail Errors.OverflowError{"HTTP request body exceeds the configured limit"}
            }

            request.body.resize(start + size)
            try .readExact(request.body[start to])

            var terminator: [2] u8
            try .readExact(terminator)
            if terminator != ['\r', '\n']
            {
                fail Errors.InvalidFormatError{"HTTP chunk is not followed by CRLF"}
            }
        }
    }

    // Reads and validates one bounded request, including Content-Length and chunked bodies.
    mtd readRequest()->ServerRequest fail
    {
        if .responseStarted or .requestPending
        {
            fail Errors.BadParameterError{}
        }

        var request:     ServerRequest
        var headerBytes: u64
        try .readRequestLine(ref request, ref headerBytes)
        let framing  = try .readHeaders(ref request, ref headerBytes)
        let isHttp11 = request.version == "HTTP/1.1"
        if isHttp11 and (framing.hostCount != 1 or framing.hasEmptyHost)
        {
            fail Errors.InvalidFormatError{"HTTP/1.1 request needs exactly one non-empty Host field"}
        }

        if framing.isChunked and framing.hasContentLength
        {
            fail Errors.InvalidFormatError{"HTTP request cannot combine Transfer-Encoding and Content-Length"}
        }

        if framing.isChunked
        {
            try .readChunkedBody(ref request, ref headerBytes)
        }
        else
        {
            if framing.contentLength > .options.maxBodyBytes
            {
                fail Errors.OverflowError{"HTTP request body exceeds the configured limit"}
            }

            request.body.resize(framing.contentLength)
            try .readExact(request.body.toSlice())
        }

        .requestsServed   += 1
        .requestMethod    = request.method
        .requestPending   = true
        .requestKeepAlive = .requestsServed < .options.maxRequestsPerConnection and
                            not framing.asksClose and
                            (isHttp11 or (framing.asksKeepAlive and not framing.isChunked))
        .responseHasNoChunks = not isHttp11
        return request
    }

    private mtd write(text: string) fail
    {
        try .stream.writeAll(cast([..] const u8, text))
    }

    private func validateResponseHeaders(headers: [..] const Header) fail
    {
        // The server writes the framing and connection fields itself.
        for header in headers where not isToken(header.name) or
                                    hasControlByte(header.value, true) or
                                    isSameName(header.name, "content-length") or
                                    isSameName(header.name, "transfer-encoding") or
                                    isSameName(header.name, "connection")
        {
            fail Errors.BadParameterError{}
        }
    }

    private mtd writeResponseHead(status: u32, headers: [..] const Header, chunked: bool, bodyLength: u64) fail
    {
        if not .requestPending or
           .responseStarted or
           status < 200 or
           status > 599 or
           (chunked and (.requestMethod == "HEAD" or isBodiless(status)))
        {
            fail Errors.BadParameterError{}
        }

        try validateResponseHeaders(headers)
        var text = Format.toString("HTTP/1.1 % %\r\n", status, reasonPhrase(status))
        for header in headers
        {
            text += Format.toString("%: %\r\n", header.name, header.value)
        }

        if chunked and .responseHasNoChunks
        {
            // Only the end of the connection can end this body.
            .requestKeepAlive = false
        }
        else if chunked
        {
            text += "Transfer-Encoding: chunked\r\n"
        }
        else if status != 204
        {
            text += Format.toString("Content-Length: %\r\n", bodyLength)
        }

        text += .requestKeepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"
        try .write(text.toString())
        .responseStarted = true
    }

    // Writes a complete response with a known body length and applies the connection policy.
    //
    // A HEAD response sends no body and reports the supplied body's length. Status 204 and 205
    // require an empty body; 204 omits Content-Length. A 304 response sends no body and may report
    // the supplied representation's length. Non-empty bodies for status 204 or 205 fail with
    // [[Core.Errors.BadParameterError]].
    mtd respond(status: u32, body: [..] const u8, headers: [..] const Header = []) fail
    {
        if (status == 204 or status == 205) and body.count != 0
        {
            fail Errors.BadParameterError{}
        }

        try .writeResponseHead(status, headers, false, body.count)
        if .requestMethod != "HEAD" and not isBodiless(status)
        {
            try .stream.writeAll(body)
        }

        .completeResponse()
    }

    // Starts a chunked response for a body whose length is not known in advance.
    //
    // Chunked responses are not available for HEAD requests or status 204, 205, or 304. These
    // responses have no body on the wire; use [[Net.Http.ServerConnection.respond]] instead.
    //
    // HTTP/1.0 has no chunks: the body of such a request's response is sent as it is, and the
    // connection closes after it.
    mtd beginChunkedResponse(status: u32, headers: [..] const Header = []) fail
    {
        try .writeResponseHead(status, headers, true, 0)
    }

    // Completes an RFC 6455 upgrade and transfers this connection to a WebSocket owner.
    mtd upgradeWebSocket(request: ServerRequest, options: WebSocketOptions = {})->WebSocket fail
        where ends .stream
    {
        if not .requestPending or .responseStarted
        {
            fail Errors.BadParameterError{}
        }

        let accept   = try webSocketValidateUpgrade(request)
        let response = Format.toString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %\r\n\r\n", accept)
        try .write(response.toString())
        .responseStarted = true
        .requestPending  = false
        return {stream: #move .stream, side: .Server, options: options, reader: #move .reader, open: true}
    }

    // Writes one chunk of a response started by [[Net.Http.ServerConnection.beginChunkedResponse]].
    mtd writeBody(bytes: [..] const u8) fail
    {
        if not .responseStarted or .responseFinished
        {
            fail Errors.BadParameterError{}
        }

        if bytes.count == 0
        {
            return
        }

        if .responseHasNoChunks
        {
            try .stream.writeAll(bytes)
            return
        }

        let prefix = Format.toString("%{X}\r\n", bytes.count)
        try .write(prefix.toString())
        try .stream.writeAll(bytes)
        try .write("\r\n")
    }

    // Completes the chunked response and applies the connection policy.
    mtd finishResponse() fail
    {
        if not .responseStarted or .responseFinished
        {
            fail Errors.BadParameterError{}
        }

        if not .responseHasNoChunks
        {
            try .write("0\r\n\r\n")
        }

        .completeResponse()
    }

    private mtd completeResponse()
    {
        .responseFinished = true
        .requestPending   = false
        if .requestKeepAlive
        {
            .responseStarted  = false
            .responseFinished = false
            .requestKeepAlive = false
        }
        else
        {
            .stream.close()
        }
    }
}
