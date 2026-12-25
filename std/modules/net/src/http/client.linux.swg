#global if #os == Swag.TargetOs.Linux
#global namespace Http

using Core

private struct CurlLibrary
{
    library:            NativeLibrary
    late globalInit:    Curl.curl_global_init_fn
    late globalCleanup: Curl.curl_global_cleanup_fn
    late versionInfo:   Curl.curl_version_info_fn
    late easyInit:      Curl.curl_easy_init_fn
    late easyCleanup:   Curl.curl_easy_cleanup_fn
    late easyReset:     Curl.curl_easy_reset_fn
    late setOption:     Curl.curl_easy_setopt_fn
    late getInfo:       Curl.curl_easy_getinfo_fn
    late perform:       Curl.curl_easy_perform_fn
    late appendHeader:  Curl.curl_slist_append_fn
    late freeHeaders:   Curl.curl_slist_free_all_fn
    late createUrl:     Curl.curl_url_fn
    late freeUrl:       Curl.curl_url_cleanup_fn
    late setUrlPart:    Curl.curl_url_set_fn
    late getUrlPart:    Curl.curl_url_get_fn
    late freeUrlText:   Curl.curl_free_fn
}

impl CurlLibrary
{
    // Sets one transfer option. libcurl reads numbers as `long`, so pass them as `s64`.
    mtd const set!{T}(request: *void, option: s32, value: T) fail => try checkCurl(.setOption(request, option, value))
}

private var g_Curl:      CurlLibrary
private var g_CurlReady: bool
private var g_CurlMutex: Swag.Mutex

private func checkCurl(code: s32) fail
{
    if code != Curl.CURLE_OK
    {
        fail NetworkError{code: code}
    }
}

private func ensureCurl()->*CurlLibrary fail
{
    func symbol!{T}(library: *const NativeLibrary, name: string)->T fail
    {
        let address = library.symbol(name)
        if not address
        {
            fail NetworkError{"required libcurl symbol is unavailable", code: Curl.CURLE_NOT_BUILT_IN}
        }

        return cast(T, address)
    }

    g_CurlMutex.lock()
    defer g_CurlMutex.unlock()
    if g_CurlReady
    {
        return ref g_Curl
    }

    var state: CurlLibrary
    state.library = catch NativeLibrary.load("libcurl.so.4")
    {
        fail NetworkError{"cannot load libcurl.so.4", code: Curl.CURLE_FAILED_INIT}
    }

    state.globalInit    = try symbol!{Curl.curl_global_init_fn}(ref state.library, "curl_global_init")
    state.globalCleanup = try symbol!{Curl.curl_global_cleanup_fn}(ref state.library, "curl_global_cleanup")
    state.versionInfo   = try symbol!{Curl.curl_version_info_fn}(ref state.library, "curl_version_info")
    state.easyInit      = try symbol!{Curl.curl_easy_init_fn}(ref state.library, "curl_easy_init")
    state.easyCleanup   = try symbol!{Curl.curl_easy_cleanup_fn}(ref state.library, "curl_easy_cleanup")
    state.easyReset     = try symbol!{Curl.curl_easy_reset_fn}(ref state.library, "curl_easy_reset")
    state.setOption     = try symbol!{Curl.curl_easy_setopt_fn}(ref state.library, "curl_easy_setopt")
    state.getInfo       = try symbol!{Curl.curl_easy_getinfo_fn}(ref state.library, "curl_easy_getinfo")
    state.perform       = try symbol!{Curl.curl_easy_perform_fn}(ref state.library, "curl_easy_perform")
    state.appendHeader  = try symbol!{Curl.curl_slist_append_fn}(ref state.library, "curl_slist_append")
    state.freeHeaders   = try symbol!{Curl.curl_slist_free_all_fn}(ref state.library, "curl_slist_free_all")
    state.createUrl     = try symbol!{Curl.curl_url_fn}(ref state.library, "curl_url")
    state.freeUrl       = try symbol!{Curl.curl_url_cleanup_fn}(ref state.library, "curl_url_cleanup")
    state.setUrlPart    = try symbol!{Curl.curl_url_set_fn}(ref state.library, "curl_url_set")
    state.getUrlPart    = try symbol!{Curl.curl_url_get_fn}(ref state.library, "curl_url_get")
    state.freeUrlText   = try symbol!{Curl.curl_free_fn}(ref state.library, "curl_free")

    // Lazy initialization happens in an already threaded program. NOSIGNAL also needs an
    // asynchronous resolver for the request deadline to cover DNS lookup.
    let version  = state.versionInfo(Curl.CURLVERSION_FIRST)
    let required = Curl.CURL_VERSION_THREADSAFE | Curl.CURL_VERSION_ASYNCHDNS
    if (version.features & required) != required
    {
        fail NetworkError{"libcurl needs thread-safe initialization and asynchronous DNS", code: Curl.CURLE_NOT_BUILT_IN}
    }

    try checkCurl(state.globalInit(Curl.CURL_GLOBAL_DEFAULT))
    g_Curl      = #move state
    g_CurlReady = true
    return ref g_Curl
}

#drop
{
    // As with other native library owners, callers must finish before Net is unloaded.
    g_CurlMutex.lock()
    defer g_CurlMutex.unlock()
    if g_CurlReady
    {
        g_Curl.globalCleanup()
        g_Curl.library.close()
        g_CurlReady = false
    }
}

// The idle transfer handles that are kept for reuse, each with the connections it opened.
private const MaxIdleHandles = 8_u64

// The native state that the requests of one [[Net.Http.Client]] share.
internal struct NativeSession
{
    mutex: Swag.Mutex
    idle:  Array!{*void}
}

impl NativeSession
{
    mtd opDrop()
    {
        for handle in .idle
        {
            g_Curl.easyCleanup(handle)
        }

        .idle.clear()
    }

    // Takes an idle handle, or makes one.
    mtd acquire(api: *CurlLibrary)->*void fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .idle.isEmpty()
        {
            let handle = .idle.back()
            .idle.removeBack()
            return handle
        }

        return try createHandle(api)
    }

    // Keeps a handle for a later request, without its options but with its connections.
    mtd release(api: *CurlLibrary, handle: *void)
    {
        api.easyReset(handle)
        .mutex.lock()
        defer .mutex.unlock()
        if .idle.count < MaxIdleHandles
        {
            .idle.add(handle)
        }
        else
        {
            api.easyCleanup(handle)
        }
    }
}

private func createHandle(api: *CurlLibrary)->*void fail
{
    let handle = api.easyInit()
    if not handle
    {
        fail NetworkError{code: Curl.CURLE_OUT_OF_MEMORY}
    }

    return handle
}

private enum TransferFailure
{
    None
    Overflow            // The headers or the body exceed their limit.
    MalformedHeader     // A response header line is invalid.
    Cancelled           // The body handler asked to stop.
    BodyRead            // The body reader broke its declared length.
    Aborted             // The caller cancelled the request.
}

// The state of one transfer, which libcurl hands back to each callback.
private struct Transfer
{
    options:              *const RequestOptions
    response:             Response
    headerParser:         ResponseHeaderParser
    bodyBytes:            u64
    requestBodyRemaining: u64
    failure:              TransferFailure
    api:                  *CurlLibrary
    request:              *void
    method:               Method
    followsBySelf:        bool     // The caller follows redirects, and has no use for their bodies.
}

#[Swag.CallingConvention(.C)]
private func sendBody(bytes: [*]u8, size, count: u64, user: maybe *void)->u64
{
    let transfer  = cast(*Transfer, unwrap user)
    let requested = Math.min(size * count, transfer.requestBodyRemaining)
    if requested == 0
    {
        return 0
    }

    let reader = unwrap transfer.options.bodyReader
    let read   = reader(transfer.options.requestContext, bytes[until requested])
    if read == 0 or read > requested
    {
        transfer.failure = .BodyRead
        return Curl.CURL_READFUNC_ABORT
    }

    transfer.requestBodyRemaining -= read
    return read
}

#[Swag.CallingConvention(.C)]
private func receiveBody(bytes: [*]u8, size, count: u64, user: maybe *void)->u64
{
    let transfer = cast(*Transfer, unwrap user)
    let options  = transfer.options
    let length   = size * count
    if length > options.maxBodyBytes - transfer.bodyBytes
    {
        transfer.failure = .Overflow
        return 0
    }

    if transfer.followsBySelf
    {
        var status: s64
        if transfer.api.getInfo(transfer.request, Curl.CURLINFO_RESPONSE_CODE, ref status) == Curl.CURLE_OK and
           isFollowedRedirect(cast(u32, status),
                              ref transfer.response,
                              transfer.method,
                              options.bodyReader != null)
        {
            return length
        }
    }

    transfer.bodyBytes += length
    if not options.bodyHandler
    {
        transfer.response.body.add(bytes[until length])
    }
    else if not options.bodyHandler(options.bodyContext, bytes[until length])
    {
        transfer.failure = .Cancelled
        return 0
    }

    return length
}

#[Swag.CallingConvention(.C)]
private func receiveHeader(bytes: [*]u8, size, count: u64, user: maybe *void)->u64
{
    let transfer = cast(*Transfer, unwrap user)
    let length   = size * count
    switch transfer.headerParser.addLine(ref transfer.response, cast(string, bytes[until length]))
    {
    case .Accepted:
        return length

    case .Malformed:
        transfer.failure = .MalformedHeader
        return 0

    case .Overflow:
        transfer.failure = .Overflow
        return 0
    }
}

// libcurl calls this regularly during a transfer; a nonzero result stops it.
#[Swag.CallingConvention(.C)]
private func checkCancellation(user: maybe *void, _, _, _, _: s64)->s32
{
    let transfer = cast(*Transfer, unwrap user)
    if not transfer.options.cancellation!.isCancelled()
    {
        return 0
    }

    transfer.failure = .Aborted
    return 1
}

// Builds the absolute URL of a request.
//
// The authority is set as separate URL components: host text cannot inject a port, user
// information or another destination through URL delimiters.
private func buildUrl(api: *CurlLibrary, host: string, port: u16, path: string, secure: bool)->String fail
{
    let url = api.createUrl()
    if not url
    {
        fail NetworkError{code: Curl.CURLE_OUT_OF_MEMORY}
    }

    defer api.freeUrl(unwrap url)

    let scheme  = secure ? "https" : "http"
    var server  = authorityHost(host)
    var service = Format.toString("%", port)
    var text: maybe [*]u8
    if api.setUrlPart(url, Curl.CURLUPART_SCHEME, scheme.buffer, 0) != Curl.CURLUE_OK or
       api.setUrlPart(url, Curl.CURLUPART_HOST, server.storage(), 0) != Curl.CURLUE_OK or
       api.setUrlPart(url, Curl.CURLUPART_PORT, service.storage(), 0) != Curl.CURLUE_OK or
       api.getUrlPart(url, Curl.CURLUPART_URL, ref text, 0) != Curl.CURLUE_OK or
       not text
    {
        fail Errors.BadParameterError{}
    }

    defer api.freeUrlText(text)

    // CURLU component setters lowercase percent escapes. Serialize only the validated
    // authority, then preserve the caller's already encoded request target verbatim.
    let authority = cast(string, cast(cstring, text))
    var result    = String.from(authority[until authority.count - 1])
    result += path
    return result
}

private func setConnectionOptions(api: *CurlLibrary, request: *void, secure: bool, options: RequestOptions) fail
{
    let allowed   = Curl.CURLPROTO_HTTP | Curl.CURLPROTO_HTTPS
    let timeoutMs = cast(s64, options.timeoutMs)
    try api.set(request, Curl.CURLOPT_PATH_AS_IS, 1_s64)
    try api.set(request, Curl.CURLOPT_HTTP_VERSION, Curl.CURL_HTTP_VERSION_1_1)
    try api.set(request, Curl.CURLOPT_PROTOCOLS, allowed)
    try api.set(request, Curl.CURLOPT_FOLLOWLOCATION, options.maxRedirects > 0 ? 1_s64 : 0_s64)
    try api.set(request, Curl.CURLOPT_MAXREDIRS, cast(s64, options.maxRedirects))
    try api.set(request, Curl.CURLOPT_REDIR_PROTOCOLS, secure ? Curl.CURLPROTO_HTTPS : allowed)
    try api.set(request, Curl.CURLOPT_NETRC, 0_s64)
    try api.set(request, Curl.CURLOPT_HTTP09_ALLOWED, 0_s64)
    try api.set(request, Curl.CURLOPT_NOSIGNAL, 1_s64)
    try api.set(request, Curl.CURLOPT_TIMEOUT_MS, timeoutMs)
    try api.set(request, Curl.CURLOPT_CONNECTTIMEOUT_MS, timeoutMs)
    try api.set(request, Curl.CURLOPT_SSL_VERIFYPEER, 1_s64)
    try api.set(request, Curl.CURLOPT_SSL_VERIFYHOST, 2_s64)
    try api.set(request, Curl.CURLOPT_PROXY_SSL_VERIFYPEER, 1_s64)
    try api.set(request, Curl.CURLOPT_PROXY_SSL_VERIFYHOST, 2_s64)
    try api.set(request, Curl.CURLOPT_SUPPRESS_CONNECT_HEADERS, 1_s64)

    // Origin headers, especially Authorization, do not belong on a proxy CONNECT request.
    try api.set(request, Curl.CURLOPT_HEADEROPT, Curl.CURLHEADER_SEPARATE)

    // Keep libcurl's system roots unless the caller supplies the standard CA overrides.
    var certFile = Env.variable("SSL_CERT_FILE")
    if not certFile.isEmpty()
    {
        try api.set(request, Curl.CURLOPT_CAINFO, certFile.storage())
        try api.set(request, Curl.CURLOPT_PROXY_CAINFO, certFile.storage())
    }

    var certDirectory = Env.variable("SSL_CERT_DIR")
    if not certDirectory.isEmpty()
    {
        try api.set(request, Curl.CURLOPT_CAPATH, certDirectory.storage())
        try api.set(request, Curl.CURLOPT_PROXY_CAPATH, certDirectory.storage())
    }
}

internal func requestNative(session: maybe *NativeSession,
                            host: string,
                            port: u16,
                            path: string,
                            secure: bool,
                            method: Method,
                            options: RequestOptions,
                            followsBySelf: bool)->Response fail
{
    let api = try ensureCurl()
    var url = try buildUrl(api, host, port, path, secure)

    var headers: maybe *Curl.curl_slist
    defer api.freeHeaders(headers)
    for header in options.headers
    {
        // A semicolon sends an empty field; a colon-only libcurl entry removes a field.
        var text = header.value.count ? Format.toString("%: %", header.name, header.value) :
                   Format.toString("%;", header.name)
        let appended = api.appendHeader(headers, text.storage())
        if not appended
        {
            fail NetworkError{code: Curl.CURLE_OUT_OF_MEMORY}
        }

        headers = appended
    }

    let request = session ? try session.acquire(api) : try createHandle(api)
    defer
    {
        if session
        {
            session.release(api, request)
        }
        else
        {
            api.easyCleanup(request)
        }
    }

    // libcurl copies the strings, but keeps the header list and the transfer until it is done.
    var agent    = String.from(options.userAgent)
    var transfer = Transfer{options: ref options,
                            requestBodyRemaining: options.requestBodyLength,
                            api: api,
                            request: request,
                            method: method,
                            followsBySelf: followsBySelf}
    try setConnectionOptions(api, request, secure, options)
    try api.set(request, Curl.CURLOPT_URL, url.storage())
    try api.set(request, Curl.CURLOPT_USERAGENT, agent.storage())
    try api.set(request, Curl.CURLOPT_HTTPHEADER, headers)
    try api.set(request, Curl.CURLOPT_WRITEDATA, ref transfer)
    try api.set(request, Curl.CURLOPT_WRITEFUNCTION, ref receiveBody)
    try api.set(request, Curl.CURLOPT_HEADERDATA, ref transfer)
    try api.set(request, Curl.CURLOPT_HEADERFUNCTION, ref receiveHeader)
    if method == .Head
    {
        try api.set(request, Curl.CURLOPT_NOBODY, 1_s64)
    }

    if method == .Post or method == .Put or method == .Patch or options.bodyReader
    {
        try api.set(request, Curl.CURLOPT_POST, 1_s64)
        try api.set(request, Curl.CURLOPT_POSTFIELDSIZE_LARGE, cast(s64, options.requestBodyLength))
        if options.bodyReader
        {
            // A streamed body cannot be replayed if a reused connection turns out to be closed.
            try api.set(request, Curl.CURLOPT_FRESH_CONNECT, 1_s64)
            try api.set(request, Curl.CURLOPT_READDATA, ref transfer)
            try api.set(request, Curl.CURLOPT_READFUNCTION, ref sendBody)
        }
    }

    var verb = String.from(methodName(method))
    if method != .Get and method != .Head and method != .Post
    {
        try api.set(request, Curl.CURLOPT_CUSTOMREQUEST, verb.storage())
    }

    if options.cancellation
    {
        try api.set(request, Curl.CURLOPT_NOPROGRESS, 0_s64)
        try api.set(request, Curl.CURLOPT_XFERINFODATA, ref transfer)
        try api.set(request, Curl.CURLOPT_XFERINFOFUNCTION, ref checkCancellation)
    }

    // A callback that stops the transfer gives a more precise cause than libcurl's code.
    let code = api.perform(request)
    switch transfer.failure
    {
    case .None:            try checkCurl(code)
    case .Overflow:        fail Errors.OverflowError{}
    case .MalformedHeader: fail NetworkError{"malformed HTTP response header", code: 0}
    case .Cancelled:       fail NetworkError{"HTTP response body handler stopped the transfer", code: Curl.CURLE_ABORTED_BY_CALLBACK}
    case .BodyRead:        fail NetworkError{"HTTP request body reader did not provide its declared length", code: Curl.CURLE_READ_ERROR}
    case .Aborted:         fail CancelledError{}
    }

    var status: s64
    try checkCurl(api.getInfo(request, Curl.CURLINFO_RESPONSE_CODE, ref status))
    transfer.response.status = cast(u32, status)
    try resolveLocation(ref transfer.response)
    return #move transfer.response
}
