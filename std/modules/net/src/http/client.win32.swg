#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Http

using Core, Win32

private const TransferChunkBytes = 8192_u64

// The native state that the requests of one [[Net.Http.Client]] share. WinHTTP pools the
// connections of a session handle.
internal struct NativeSession
{
    mutex:  Swag.Mutex
    handle: HINTERNET
}

impl NativeSession
{
    mtd opDrop()
    {
        if .handle
        {
            discard WinHttpCloseHandle(.handle)
            .handle = null
        }
    }

    // Returns the session handle, opening it for the first request.
    mtd open(agent: string)->HINTERNET fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .handle
        {
            .handle = try openSession(agent)
        }

        return .handle
    }
}

private func openSession(agent: string)->HINTERNET fail
{
    let text = Utf16.toZeroTerminated(agent)
    return try checkHandle(WinHttpOpen(text.buffer, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0))
}

private func checkCancellation(options: RequestOptions) fail
{
    if options.cancellation and options.cancellation.isCancelled()
    {
        fail CancelledError{}
    }
}

private func checkWinHttp(result: BOOL) fail
{
    if not result
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }
}

private func checkHandle(handle: HINTERNET)->HINTERNET fail
{
    if not handle
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    return handle
}

private func readResponseHeaders(request: HINTERNET, response: *Response) fail
{
    // The first call only asks for the size of the text, in bytes, with its final zero.
    var length: u32
    if not WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, null, null, ref length, null)
    {
        let code = GetLastError()
        if code != ERROR_INSUFFICIENT_BUFFER
        {
            fail NetworkError{code: cast(s32, code)}
        }
    }

    if length > (MaxResponseHeaderBytes + 1) * #sizeof(u16) or length % #sizeof(u16) != 0
    {
        fail Errors.OverflowError{}
    }

    var buffer: Array!{u16}
    buffer.resize(length / #sizeof(u16))
    try checkWinHttp(WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, null, buffer.storage(), ref length, null))

    var characterCount = length / #sizeof(u16)
    while characterCount > 0 and buffer[characterCount - 1] == 0
    {
        characterCount -= 1
    }

    let text = Utf8.fromUtf16(buffer.toSlice()[until characterCount])
    var parser:    ResponseHeaderParser
    var lineStart: u64
    while lineStart < text.count
    {
        let lineFeed = Utf8.indexOf(text, '\n', lineStart)
        let lineEnd  = lineFeed == Swag.U64.Max ? text.count : lineFeed + 1
        switch parser.addLine(response, text[lineStart until lineEnd])
        {
        case .Accepted:  break
        case .Malformed: fail NetworkError{"malformed HTTP response header", code: 0}
        case .Overflow:  fail Errors.OverflowError{}
        }

        lineStart = lineEnd
    }

    try resolveLocation(response)
}

private func writeRequestBody(request: HINTERNET, options: PostOptions) fail
{
    var remaining = options.requestBodyLength
    var chunk: [TransferChunkBytes] u8
    while remaining > 0
    {
        try checkCancellation(options)
        let requested = Math.min(remaining, chunk.count)
        let reader    = unwrap options.bodyReader
        let read      = reader(options.requestContext, chunk[until requested])
        if read == 0 or read > requested
        {
            fail NetworkError{"HTTP request body reader did not provide its declared length", code: 0}
        }

        var offset = 0_u64
        while offset < read
        {
            var written: u32
            try checkWinHttp(WinHttpWriteData(request, ref chunk[offset], cast(u32, read - offset), ref written))
            if written == 0
            {
                fail NetworkError{"HTTP transport stopped accepting request bytes", code: 0}
            }

            offset += written
        }

        remaining -= read
    }
}

private func readResponseBody(request: HINTERNET, options: GetOptions, response: *Response) fail
{
    var bodyBytes = 0_u64
    var chunk: [TransferChunkBytes] u8
    for
    {
        try checkCancellation(options)
        var received: u32
        try checkWinHttp(WinHttpReadData(request, ref chunk[0], chunk.count, ref received))
        if received == 0
        {
            return
        }

        if received > options.maxBodyBytes - bodyBytes
        {
            fail Errors.OverflowError{}
        }

        bodyBytes += received
        let bytes = chunk[until received]
        if not options.bodyHandler
        {
            response.body.add(bytes)
        }
        else if not options.bodyHandler(options.bodyContext, bytes)
        {
            fail NetworkError{"HTTP response body handler stopped the transfer", code: ERROR_OPERATION_ABORTED}
        }
    }
}

private func setOption(request: HINTERNET, option, value: u32) fail
{
    var storage = value
    try checkWinHttp(WinHttpSetOption(request, option, ref storage, #sizeof(u32)))
}

private func setTimeouts(handle: HINTERNET, timeoutMs: u32) fail
{
    let timeout = cast(s32, timeoutMs)
    try checkWinHttp(WinHttpSetTimeouts(handle, timeout, timeout, timeout, timeout))
}

private func setRedirects(request: HINTERNET, maxRedirects: u32, secure: bool) fail
{
    if maxRedirects == 0
    {
        try setOption(request, WINHTTP_OPTION_REDIRECT_POLICY, WINHTTP_OPTION_REDIRECT_POLICY_NEVER)
        return
    }

    try setOption(request,
                  WINHTTP_OPTION_REDIRECT_POLICY,
                  secure ? WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP :
                  WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS)
    try setOption(request, WINHTTP_OPTION_MAX_HTTP_AUTOMATIC_REDIRECTS, maxRedirects)
}

func requestNative(session: maybe *NativeSession,
                   host: string,
                   port: u16,
                   path: string,
                   secure: bool,
                   method: Method,
                   options: RequestOptions,
                   followsBySelf: bool)->Response fail
{
    var headers: String
    for header in options.headers
    {
        headers += Format.toString("%: %\r\n", header.name, header.value)
    }

    // A shared session has the agent of its first request.
    if session
    {
        var named = false
        for header in options.headers where isSameName(header.name, "user-agent")
        {
            named = true
        }

        if not named
        {
            headers += Format.toString("User-Agent: %\r\n", options.userAgent)
        }
    }

    let server        = Utf16.toZeroTerminated(authorityHost(host))
    let objectName    = Utf16.toZeroTerminated(path)
    let nativeHeaders = Utf16.toZeroTerminated(headers)
    let verb          = Utf16.toZeroTerminated(methodName(method))

    let opened = session ? try session.open(options.userAgent) : try openSession(options.userAgent)
    defer
    {
        if not session
        {
            discard WinHttpCloseHandle(opened)
        }
    }

    if not session
    {
        try setTimeouts(opened, options.timeoutMs)
    }

    let connection = try checkHandle(WinHttpConnect(opened, server.buffer, port, 0))
    defer discard WinHttpCloseHandle(connection)

    let flags   = secure ? WINHTTP_FLAG_SECURE : 0
    let request = try checkHandle(WinHttpOpenRequest(connection, verb.buffer, objectName.buffer, null, null, null, flags))
    defer discard WinHttpCloseHandle(request)
    try setTimeouts(request, options.timeoutMs)
    try setOption(request, WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, options.timeoutMs)
    try setRedirects(request, options.maxRedirects, secure)

    // The client of a shared session applies its own cookie rules.
    if session
    {
        try setOption(request, WINHTTP_OPTION_DISABLE_FEATURE, WINHTTP_DISABLE_COOKIES)
    }

    let bodyLength = cast(u32, options.requestBodyLength)
    try checkWinHttp(WinHttpSendRequest(request, nativeHeaders.buffer, Swag.U32.Max, null, 0, bodyLength, 0))
    try writeRequestBody(request, options)
    try checkWinHttp(WinHttpReceiveResponse(request, null))
    try checkCancellation(options)

    var result: Response
    var statusSize = cast(u32, #sizeof(u32))
    try checkWinHttp(WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null, ref result.status, ref statusSize, null))
    try readResponseHeaders(request, ref result)
    if not followsBySelf or not isFollowedRedirect(result.status, ref result, method, options.bodyReader != null)
    {
        try readResponseBody(request, options, ref result)
    }

    return result
}
