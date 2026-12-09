#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Http

using Core, Win32

private func queryResponseHeaders(request: HINTERNET, response: *Response) fail
{
    var length: u32
    if not WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, null, null, ref length, null)
    {
        let code = GetLastError()
        if code != ERROR_INSUFFICIENT_BUFFER
        {
            fail NetworkError{code: cast(s32, code)}
        }
    }

    if length > 131074 or length % 2 != 0
    {
        fail Errors.OverflowError{}
    }

    var buffer: Array!{u16}
    buffer.resize(length / 2)
    if not WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, null, buffer.storage(), ref length, null)
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    var characterCount = length / 2
    while characterCount > 0 and buffer[characterCount - 1] == 0
    {
        characterCount -= 1
    }

    try parseResponseHeaders(Utf8.fromUtf16(buffer.toSlice()[0 until characterCount]), response)
}

func getNative(host: string, port: u16, path: string, secure = true, options: GetOptions = {})->Response fail
{
    return try requestNative(host, port, path, secure, options, false)
}

func postNative(host: string, port: u16, path: string, secure: bool, options: PostOptions)->Response fail
{
    return try requestNative(host, port, path, secure, options, true)
}

private func writeRequestBody(request: HINTERNET, options: PostOptions) fail
{
    var remaining = options.requestBodyLength
    var chunk: [8192] u8
    while remaining > 0
    {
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
            let count = cast(u32, read - offset)
            if not WinHttpWriteData(request, ref chunk[offset], count, ref written)
            {
                fail NetworkError{code: cast(s32, GetLastError())}
            }

            if written == 0
            {
                fail NetworkError{"HTTP transport stopped accepting request bytes", code: 0}
            }

            offset += written
        }

        remaining -= read
    }
}

private func requestNative(host: string, port: u16, path: string, secure: bool, options: GetOptions, post: bool)->Response fail
{
    var headers: String
    for header in options.headers
    {
        headers += header.name
        headers += ": "
        headers += header.value
        headers += "\r\n"
    }

    let agent = Utf16.toZeroTerminated(options.userAgent)
    var serverName: String
    if Utf8.indexOf(host, ':') != Swag.U64.Max
    {
        serverName = Format.toString("[%]", host)
    }
    else
    {
        serverName = String.from(host)
    }

    let server        = Utf16.toZeroTerminated(serverName)
    let objectName    = Utf16.toZeroTerminated(path)
    let nativeHeaders = Utf16.toZeroTerminated(headers)
    let verb          = Utf16.toZeroTerminated(post ? "POST" : "GET")
    let session       = WinHttpOpen(agent.buffer, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0)
    if not session
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    defer discard WinHttpCloseHandle(session)

    let timeout = cast(s32, options.timeoutMs)
    if not WinHttpSetTimeouts(session, timeout, timeout, timeout, timeout)
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    let connection = WinHttpConnect(session, server.buffer, port, 0)
    if not connection
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    defer discard WinHttpCloseHandle(connection)
    let request = WinHttpOpenRequest(connection, verb.buffer, objectName.buffer, null, null, null, secure ? WINHTTP_FLAG_SECURE : 0)
    if not request
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    defer discard WinHttpCloseHandle(request)

    if not WinHttpSetTimeouts(request, timeout, timeout, timeout, timeout)
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    var responseTimeout = options.timeoutMs
    if not WinHttpSetOption(request, WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, ref responseTimeout, #sizeof(u32))
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    var redirectPolicy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER
    if options.maxRedirects > 0
    {
        redirectPolicy = secure ? WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP : WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS
    }

    if not WinHttpSetOption(request, WINHTTP_OPTION_REDIRECT_POLICY, ref redirectPolicy, #sizeof(u32))
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    if options.maxRedirects > 0
    {
        var maximumRedirects = cast(u32, options.maxRedirects)
        if not WinHttpSetOption(request, WINHTTP_OPTION_MAX_HTTP_AUTOMATIC_REDIRECTS, ref maximumRedirects, #sizeof(u32))
        {
            fail NetworkError{code: cast(s32, GetLastError())}
        }
    }

    let bodyLength = post ? cast(u32, options.requestBodyLength) : 0_u32
    if not WinHttpSendRequest(request, nativeHeaders.buffer, Swag.U32.Max, null, 0, bodyLength, 0)
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    if post and options.requestBodyLength > 0
    {
        try writeRequestBody(request, options)
    }

    if not WinHttpReceiveResponse(request, null)
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    var result: Response
    var statusSize = cast(u32, #sizeof(u32))
    if not WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null, ref result.status, ref statusSize, null)
    {
        fail NetworkError{code: cast(s32, GetLastError())}
    }

    try queryResponseHeaders(request, ref result)

    var chunk: [8192] u8
    var bodyBytes = 0_u64
    while true
    {
        var received: u32
        if not WinHttpReadData(request, ref chunk[0], chunk.count, ref received)
        {
            fail NetworkError{code: cast(s32, GetLastError())}
        }

        if received == 0
        {
            break
        }

        if received > options.maxBodyBytes - Math.min(options.maxBodyBytes, bodyBytes)
        {
            fail Errors.OverflowError{}
        }

        bodyBytes += received
        if options.bodyHandler
        {
            if not options.bodyHandler(options.bodyContext, chunk[0 until received])
            {
                fail NetworkError{"HTTP response body handler stopped the transfer", code: 995}
            }
        }
        else
        {
            result.body.add(chunk[0 until received])
        }
    }

    return result
}
