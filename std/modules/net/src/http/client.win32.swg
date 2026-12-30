#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Http

using Core, Win32

private const TransferChunkBytes = 8192_u64

// The native state that the requests of one [[Net.Http.Client]] share. WinHTTP pools the
// connections of a session handle.
internal struct NativeSession
{
    #[Swag.Level("HttpSession")]
    mutex: Swag.Mutex
    #[Swag.GuardedBy("mutex")]
    handle: HINTERNET
}

impl NativeSession
{
    mtd opDrop()
    {
        Sync.scopedLock(ref .mutex)
        closeHandle(.handle)
        .handle = null
    }

    // Returns the session handle, opening it for the first request.
    mtd open(agent: string)->HINTERNET fail
    {
        Sync.scopedLock(ref .mutex)
        if not .handle
        {
            .handle = try openSession(agent)
        }

        return .handle
    }
}

/*
The calls of WinHTTP. A handle is a number for WinHTTP, which refuses one that is not open.
*/

private func lastError()->u32
{
    #[Swag.Trusted("The system receives nothing and gives a number")]
    {
        return GetLastError()
    }
}

private func closeHandle(handle: HINTERNET)
{
    if handle
    {
        #[Swag.Trusted("The system receives a handle, which its owner closes once")]
        {
            discard WinHttpCloseHandle(handle)
        }
    }
}

private func openSession(agent: string)->HINTERNET fail
    where result from nothing
{
    let text = Utf16.toZeroTerminated(agent)
    #[Swag.Trusted("The system copies the text, which ends with a zero")]
    {
        return try checkHandle(WinHttpOpen(text.buffer, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0))
    }
}

private func connect(session: HINTERNET, host: string, port: u16)->HINTERNET fail
    where result from nothing
{
    let text = Utf16.toZeroTerminated(host)
    #[Swag.Trusted("The system copies the text, which ends with a zero")]
    {
        return try checkHandle(WinHttpConnect(session, text.buffer, port, 0))
    }
}

private func openRequest(connection: HINTERNET, method: Method, path: string, flags: u32)->HINTERNET fail
    where result from nothing
{
    let verb = Utf16.toZeroTerminated(methodName(method))
    let name = Utf16.toZeroTerminated(path)
    #[Swag.Trusted("The system copies the two texts, which end with a zero")]
    {
        return try checkHandle(WinHttpOpenRequest(connection, verb.buffer, name.buffer, null, null, null, flags))
    }
}

// Asks for `query` into `buffer`, or only for the size of the text when it is empty.
//
// `length` receives the number of bytes of the answer, with its final zero when it does not fit.
private func queryHeaders(request: HINTERNET, query: u32, buffer: [..] u16, length: *u32)->BOOL
{
    deref length = cast(u32, buffer.count * #sizeof(u16))
    #[Swag.Trusted("The system writes at most 'length' bytes, which is the size of the slice")]
    {
        return WinHttpQueryHeaders(request, query, null, buffer.count ? buffer.buffer : null, length, null)
    }
}

private func queryStatus(request: HINTERNET, status: *u32)->BOOL
{
    var length = cast(u32, #sizeof(u32))
    #[Swag.Trusted("The system writes at most 'length' bytes, which is the size of the number")]
    {
        return WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null, status, ref length, null)
    }
}

private func writeData(request: HINTERNET, bytes: [..] u8, written: *u32)->BOOL
{
    #[Swag.Trusted("The system reads the bytes of the slice")]
    {
        return WinHttpWriteData(request, bytes.buffer, cast(u32, bytes.count), written)
    }
}

private func readData(request: HINTERNET, bytes: [..] u8, received: *u32)->BOOL
{
    #[Swag.Trusted("The system writes at most the bytes of the slice")]
    {
        return WinHttpReadData(request, bytes.buffer, cast(u32, bytes.count), received)
    }
}

private func sendRequest(request: HINTERNET, headers: string, bodyLength: u32) fail
{
    let text = Utf16.toZeroTerminated(headers)
    #[Swag.Trusted("The system reads the text up to its final zero, before the call returns")]
    {
        try checkWinHttp(WinHttpSendRequest(request, text.buffer, Swag.U32.Max, null, 0, bodyLength, 0))
    }
}

private func receiveResponse(request: HINTERNET)->BOOL
{
    #[Swag.Trusted("The system receives a handle")]
    {
        return WinHttpReceiveResponse(request, null)
    }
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
        fail NetworkError{code: cast(s32, lastError())}
    }
}

// Fails when a call gave no handle, with its error.
private func checkHandle(handle: HINTERNET)->HINTERNET fail
{
    if not handle
    {
        fail NetworkError{code: cast(s32, lastError())}
    }

    return handle
}

private func readResponseHeaders(request: HINTERNET, response: *Response) fail
{
    // The first call only asks for the size of the text, in bytes, with its final zero.
    var length: u32
    if not queryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, [], ref length)
    {
        let code = lastError()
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
    try checkWinHttp(queryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, buffer.toSlice(), ref length))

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
        var read: u64
        #[Swag.Trusted("The caller gives this reader with the context that it expects")]
        {
            read = reader(options.requestContext, chunk[until requested])
        }

        if read == 0 or read > requested
        {
            fail NetworkError{"HTTP request body reader did not provide its declared length", code: 0}
        }

        var offset = 0_u64
        while offset < read
        {
            var written: u32
            try checkWinHttp(writeData(request, chunk[offset until read], ref written))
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
        try checkWinHttp(readData(request, chunk, ref received))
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
            continue
        }

        var isTaken: bool
        #[Swag.Trusted("The caller gives this handler with the context that it expects")]
        {
            isTaken = options.bodyHandler(options.bodyContext, bytes)
        }

        if not isTaken
        {
            fail NetworkError{"HTTP response body handler stopped the transfer", code: ERROR_OPERATION_ABORTED}
        }
    }
}

private func setOption(request: HINTERNET, option, value: u32) fail
{
    var storage = value
    #[Swag.Trusted("The system reads one number, which is there")]
    {
        try checkWinHttp(WinHttpSetOption(request, option, ref storage, #sizeof(u32)))
    }
}

private func setTimeouts(handle: HINTERNET, timeoutMs: u32) fail
{
    let timeout = cast(s32, timeoutMs)
    #[Swag.Trusted("The system receives a handle and numbers")]
    {
        try checkWinHttp(WinHttpSetTimeouts(handle, timeout, timeout, timeout, timeout))
    }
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
                   host:          string,
                   port:          u16,
                   path:          string,
                   secure:        bool,
                   method:        Method,
                   options:       RequestOptions,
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

    let opened = session ? try session.open(options.userAgent) : try openSession(options.userAgent)
    defer
    {
        if not session
        {
            closeHandle(opened)
        }
    }

    if not session
    {
        try setTimeouts(opened, options.timeoutMs)
    }

    let connection = try connect(opened, authorityHost(host), port)
    defer closeHandle(connection)

    let flags   = secure ? WINHTTP_FLAG_SECURE : 0
    let request = try openRequest(connection, method, path, flags)
    defer closeHandle(request)
    try setTimeouts(request, options.timeoutMs)
    try setOption(request, WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, options.timeoutMs)
    try setRedirects(request, options.maxRedirects, secure)

    // The client of a shared session applies its own cookie rules.
    if session
    {
        try setOption(request, WINHTTP_OPTION_DISABLE_FEATURE, WINHTTP_DISABLE_COOKIES)
    }

    let bodyLength = cast(u32, options.requestBodyLength)
    try sendRequest(request, headers, bodyLength)
    try writeRequestBody(request, options)
    try checkWinHttp(receiveResponse(request))
    try checkCancellation(options)

    var result: Response
    try checkWinHttp(queryStatus(request, ref result.status))
    try readResponseHeaders(request, ref result)
    if not followsBySelf or not isFollowedRedirect(result.status, ref result, method, options.bodyReader != null)
    {
        try readResponseBody(request, options, ref result)
    }

    return result
}
