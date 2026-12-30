#global if #os == Swag.TargetOs.Linux
#global namespace Http

using Core

// The functions of the library. Each request has a copy, and calls them without a lock.
private struct CurlApi
{
    private
    {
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
}

impl CurlApi
{
    // Finds the functions in `library`, which stays loaded until the module ends.
    mtd bind(library: *const NativeLibrary) fail
    {
        #[Swag.Trusted("libcurl exports each function under its name, with the signature of its declaration")]
        func symbol!{T}(library: *const NativeLibrary, name: string)->T fail
        {
            let address = library.symbol(name)
            if not address
            {
                fail NetworkError{"required libcurl symbol is unavailable", code: Curl.CURLE_NOT_BUILT_IN}
            }

            return cast(T, address)
        }

        .globalInit    = try symbol!{Curl.curl_global_init_fn}(library, "curl_global_init")
        .globalCleanup = try symbol!{Curl.curl_global_cleanup_fn}(library, "curl_global_cleanup")
        .versionInfo   = try symbol!{Curl.curl_version_info_fn}(library, "curl_version_info")
        .easyInit      = try symbol!{Curl.curl_easy_init_fn}(library, "curl_easy_init")
        .easyCleanup   = try symbol!{Curl.curl_easy_cleanup_fn}(library, "curl_easy_cleanup")
        .easyReset     = try symbol!{Curl.curl_easy_reset_fn}(library, "curl_easy_reset")
        .setOption     = try symbol!{Curl.curl_easy_setopt_fn}(library, "curl_easy_setopt")
        .getInfo       = try symbol!{Curl.curl_easy_getinfo_fn}(library, "curl_easy_getinfo")
        .perform       = try symbol!{Curl.curl_easy_perform_fn}(library, "curl_easy_perform")
        .appendHeader  = try symbol!{Curl.curl_slist_append_fn}(library, "curl_slist_append")
        .freeHeaders   = try symbol!{Curl.curl_slist_free_all_fn}(library, "curl_slist_free_all")
        .createUrl     = try symbol!{Curl.curl_url_fn}(library, "curl_url")
        .freeUrl       = try symbol!{Curl.curl_url_cleanup_fn}(library, "curl_url_cleanup")
        .setUrlPart    = try symbol!{Curl.curl_url_set_fn}(library, "curl_url_set")
        .getUrlPart    = try symbol!{Curl.curl_url_get_fn}(library, "curl_url_get")
        .freeUrlText   = try symbol!{Curl.curl_free_fn}(library, "curl_free")
    }

    // Prepares the library, which counts these calls: each one owes a call of `finish`.
    mtd const start() fail
    {
        var features, code: s32
        #[Swag.Trusted("libcurl receives numbers. Its version is a constant of the library")]
        {
            features = .versionInfo(Curl.CURLVERSION_FIRST).features
        }

        // Lazy initialization happens in an already threaded program. NOSIGNAL also needs an
        // asynchronous resolver for the request deadline to cover DNS lookup.
        let required = Curl.CURL_VERSION_THREADSAFE | Curl.CURL_VERSION_ASYNCHDNS
        if (features & required) != required
        {
            fail NetworkError{"libcurl needs thread-safe initialization and asynchronous DNS", code: Curl.CURLE_NOT_BUILT_IN}
        }

        #[Swag.Trusted("libcurl receives a number, and this version takes the call from any thread")]
        {
            code = .globalInit(Curl.CURL_GLOBAL_DEFAULT)
        }

        try checkCurl(code)
    }

    mtd const finish()
    {
        #[Swag.Trusted("libcurl receives nothing, and counts the calls that 'start' made")]
        {
            .globalCleanup()
        }
    }
}

#[Swag.Level("HttpCurl")]
private var g_CurlMutex: Swag.Mutex
#[Swag.GuardedBy("g_CurlMutex")]
private var g_CurlLibrary: NativeLibrary
#[Swag.GuardedBy("g_CurlMutex")]
private var g_Curl: CurlApi
#[Swag.GuardedBy("g_CurlMutex")]
private var g_CurlReady: bool

private func checkCurl(code: s32) fail
{
    if code != Curl.CURLE_OK
    {
        fail NetworkError{code: code}
    }
}

// Returns the functions of libcurl, which the first request loads.
private func ensureCurl()->CurlApi fail
{
    scope
    {
        Sync.scopedLock(ref g_CurlMutex)
        if g_CurlReady
        {
            return g_Curl
        }
    }

    // Loading runs code that takes locks of its own, so it holds none here. Two first requests can both load the library.
    var library = catch NativeLibrary.load("libcurl.so.4")
    {
        fail NetworkError{"cannot load libcurl.so.4", code: Curl.CURLE_FAILED_INIT}
    }

    var api: CurlApi
    try api.bind(ref library)
    try api.start()

    scope
    {
        Sync.scopedLock(ref g_CurlMutex)
        if not g_CurlReady
        {
            swap(ref g_CurlLibrary, ref library)
            g_Curl      = api
            g_CurlReady = true
            return api
        }
    }

    api.finish()
    return try ensureCurl()
}

#drop
{
    // As with other native library owners, callers must finish before Net is unloaded.
    var library: NativeLibrary
    var api:     CurlApi
    scope
    {
        Sync.scopedLock(ref g_CurlMutex)
        if not g_CurlReady
        {
            return
        }

        swap(ref g_CurlLibrary, ref library)
        api         = g_Curl
        g_CurlReady = false
    }

    api.finish()
}

/*
What libcurl allocates.
*/

// Options that libcurl reads as `long`, or as `curl_off_t` from 30000.
private func isNumberOption(option: s32)->bool => option < 10_000 or option >= 30_000

// Options whose text libcurl copies.
private enum TextOption: s32
{
    Url                  = Curl.CURLOPT_URL
    UserAgent            = Curl.CURLOPT_USERAGENT
    CustomRequest        = Curl.CURLOPT_CUSTOMREQUEST
    CertificateFile      = Curl.CURLOPT_CAINFO
    CertificateDirectory = Curl.CURLOPT_CAPATH
    ProxyFile            = Curl.CURLOPT_PROXY_CAINFO
    ProxyDirectory       = Curl.CURLOPT_PROXY_CAPATH
}

// Owns one transfer handle, with its options and the connections it opened.
#[Swag.NoCopy]
private struct TransferHandle
{
    private
    {
        #[Swag.Owns]
        address: maybe *Curl.CURL     // Null once it moved.
        api:     CurlApi
    }
}

impl TransferHandle
{
    mtd opDrop()
    {
        if .address
        {
            #[Swag.Trusted("The handle is the one that 'create' received, and nothing else has it")]
            {
                .api.easyCleanup(.address)
            }
        }
    }

    mtd const isOpen()->bool => .address != null

    func create(api: CurlApi)->TransferHandle fail
    {
        var result: #returntype
        result.api = api
        #[Swag.Trusted("libcurl gives a new handle, which this value owns")]
        {
            result.address = api.easyInit()
        }

        if not result.address
        {
            fail NetworkError{code: Curl.CURLE_OUT_OF_MEMORY}
        }

        return result
    }

    // Takes the options away, and keeps the connections.
    mtd reset()
    {
        #[Swag.Trusted("The handle is open, and no transfer runs: 'perform' returned")]
        {
            .api.easyReset(unwrap .address)
        }
    }

    // Sets an option that is a number.
    mtd set(option: s32, value: s64) fail
    {
        Swag.assert(isNumberOption(option))
        var code: s32
        #[Swag.Trusted("libcurl reads the number of such an option as a 'long', which has the size of 's64'")]
        {
            code = .api.setOption(unwrap .address, option, value)
        }

        try checkCurl(code)
    }

    // Sets an option that is a text.
    mtd set(option: TextOption, value: string) fail
    {
        var text = String.from(value)
        var code: s32
        #[Swag.Trusted("The text ends with a zero, and libcurl copies the one of such an option")]
        {
            code = .api.setOption(unwrap .address, cast(s32, option), text.storage())
        }

        try checkCurl(code)
    }

    // Returns the status of the last response, or zero when there is none.
    mtd const status()->u32
    {
        var status: s64
        #[Swag.Trusted("libcurl writes one 'long', which has the size of 's64'")]
        {
            discard .api.getInfo(unwrap .address, Curl.CURLINFO_RESPONSE_CODE, ref status)
        }

        return cast(u32, status)
    }

    // Runs the transfer that the options describe, and returns the code of libcurl.
    mtd perform(transfer: *Transfer, headers: *HeaderList)->s32
        where ends transfer.response
    {
        #[Swag.Trusted("The transfer and the headers live until the call returns, and libcurl calls the functions only before")]
        {
            let options     = transfer.options
            let user: *void = transfer

            func setOne!{T}(handle: *TransferHandle, code: *s32, option: s32, value: T)
            {
                if deref code == Curl.CURLE_OK
                {
                    deref code = handle.api.setOption(unwrap handle.address, option, value)
                }
            }

            var code: s32
            setOne(me, ref code, Curl.CURLOPT_HTTPHEADER, headers.first)
            setOne(me, ref code, Curl.CURLOPT_WRITEDATA, user)
            setOne(me, ref code, Curl.CURLOPT_WRITEFUNCTION, ref receiveBody)
            setOne(me, ref code, Curl.CURLOPT_HEADERDATA, user)
            setOne(me, ref code, Curl.CURLOPT_HEADERFUNCTION, ref receiveHeader)
            if options.bodyReader
            {
                setOne(me, ref code, Curl.CURLOPT_READDATA, user)
                setOne(me, ref code, Curl.CURLOPT_READFUNCTION, ref sendBody)
            }

            if options.cancellation
            {
                setOne(me, ref code, Curl.CURLOPT_XFERINFODATA, user)
                setOne(me, ref code, Curl.CURLOPT_XFERINFOFUNCTION, ref checkCancellation)
            }

            return code == Curl.CURLE_OK ? .api.perform(unwrap .address) : code
        }
    }
}

// Owns the header fields of a request.
#[Swag.NoCopy]
private struct HeaderList
{
    private
    {
        #[Swag.Owns]
        first: maybe *Curl.curl_slist
        api:   CurlApi
    }
}

impl HeaderList
{
    mtd opDrop()
    {
        #[Swag.Trusted("The list is the one that 'add' received, or null, and nothing else has it")]
        {
            .api.freeHeaders(.first)
        }
    }

    func create(api: CurlApi)->HeaderList => {api: api}

    mtd add(value: string) fail
    {
        var text = String.from(value)
        #[Swag.Trusted("The text ends with a zero, and libcurl copies it. It gives the same list, or null and leaves the list as it is")]
        {
            let appended = .api.appendHeader(.first, text.storage())
            if not appended
            {
                fail NetworkError{code: Curl.CURLE_OUT_OF_MEMORY}
            }

            .first = appended
        }
    }
}

// The idle transfer handles that are kept for reuse, each with the connections it opened.
private const MaxIdleHandles = 8_u64

// The native state that the requests of one [[Net.Http.Client]] share.
internal struct NativeSession
{
    #[Swag.Level("HttpSession")]
    mutex: Swag.Mutex
    #[Swag.GuardedBy("mutex")]
    idle: [MaxIdleHandles] TransferHandle
    #[Swag.GuardedBy("mutex")]
    idleCount: u64
}

impl NativeSession
{
    // Takes an idle handle, or makes one.
    mtd acquire(api: CurlApi)->TransferHandle fail
        where ends me
    {
        var result: #returntype
        scope
        {
            Sync.scopedLock(ref .mutex)
            if .idleCount > 0
            {
                .idleCount -= 1
                swap(ref result, ref .idle[.idleCount])
            }
        }

        return result.isOpen() ? #move result : try TransferHandle.create(api)
    }

    // Keeps a handle for a later request, without its options but with its connections.
    mtd release(handle: *TransferHandle)
        where ends me
        where ends handle
    {
        handle.reset()
        Sync.scopedLock(ref .mutex)
        if .idleCount < MaxIdleHandles
        {
            swap(handle, ref .idle[.idleCount])
            .idleCount += 1
        }
    }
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
    #[Swag.View]
    options:              *const RequestOptions
    response:             Response
    headerParser:         ResponseHeaderParser
    bodyBytes:            u64
    requestBodyRemaining: u64
    failure:              TransferFailure
    #[Swag.View]
    request:       *const TransferHandle
    method:        Method
    followsBySelf: bool     // The caller follows redirects, and has no use for their bodies.
}

#[Swag.Trusted("libcurl gives back the transfer of the running 'perform', and a place for 'length' bytes"),
    Swag.CallingConvention(.C)]

private func sendBody(bytes: [*]u8, size, count: u64, user: maybe *void)->u64
{
    let length = size * count
    return sendChunk(cast(*Transfer, unwrap user), Swag.makeSlice(bytes, length))
}

private func sendChunk(transfer: *Transfer, bytes: [..] u8)->u64
{
    let requested = Math.min(bytes.count, transfer.requestBodyRemaining)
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

#[Swag.Trusted("libcurl gives back the transfer of the running 'perform', and 'length' bytes"),
    Swag.CallingConvention(.C)]

private func receiveBody(bytes: [*]u8, size, count: u64, user: maybe *void)->u64
{
    let length = size * count
    return receiveChunk(cast(*Transfer, unwrap user), Swag.makeSlice(bytes, length))
}

private func receiveChunk(transfer: *Transfer, bytes: [..] const u8)->u64
{
    let options = transfer.options
    let length  = bytes.count
    if length > options.maxBodyBytes - transfer.bodyBytes
    {
        transfer.failure = .Overflow
        return 0
    }

    if transfer.followsBySelf
    {
        if isFollowedRedirect(transfer.request.status(),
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
        transfer.response.body.add(bytes)
    }
    else if not options.bodyHandler(options.bodyContext, bytes)
    {
        transfer.failure = .Cancelled
        return 0
    }

    return length
}

#[Swag.Trusted("libcurl gives back the transfer of the running 'perform', and 'length' bytes"),
    Swag.CallingConvention(.C)]

private func receiveHeader(bytes: [*]u8, size, count: u64, user: maybe *void)->u64
{
    let length = size * count
    return receiveLine(cast(*Transfer, unwrap user), Swag.makeSlice(bytes, length))
}

private func receiveLine(transfer: *Transfer, bytes: [..] const u8)->u64
{
    switch transfer.headerParser.addLine(ref transfer.response, cast(string, bytes))
    {
    case .Accepted:
        return bytes.count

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
    #[Swag.Trusted("libcurl gives back the transfer of the running 'perform', which has a cancellation")]
    {
        let transfer = cast(*Transfer, unwrap user)
        if not transfer.options.cancellation!.isCancelled()
        {
            return 0
        }

        transfer.failure = .Aborted
        return 1
    }
}

// Builds the absolute URL of a request.
//
// The authority is set as separate URL components: host text cannot inject a port, user
// information or another destination through URL delimiters.
private func buildUrl(api: CurlApi, host: string, port: u16, path: string, secure: bool)->String fail
{
    let scheme  = secure ? "https" : "http"
    var server  = authorityHost(host)
    var service = Format.toString("%", port)
    var result: String

    #[Swag.Trusted("The three texts end with a zero and libcurl copies them. It gives a new URL and a new text, which are given back here")]
    {
        let url = api.createUrl()
        if not url
        {
            fail NetworkError{code: Curl.CURLE_OUT_OF_MEMORY}
        }

        defer api.freeUrl(unwrap url)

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
        result = String.from(authority[until authority.count - 1])
    }

    result += path
    return result
}

private func setConnectionOptions(request: *TransferHandle, secure: bool, options: RequestOptions) fail
{
    let allowed   = Curl.CURLPROTO_HTTP | Curl.CURLPROTO_HTTPS
    let timeoutMs = cast(s64, options.timeoutMs)
    try request.set(Curl.CURLOPT_PATH_AS_IS, 1)
    try request.set(Curl.CURLOPT_HTTP_VERSION, Curl.CURL_HTTP_VERSION_1_1)
    try request.set(Curl.CURLOPT_PROTOCOLS, allowed)
    try request.set(Curl.CURLOPT_FOLLOWLOCATION, options.maxRedirects > 0 ? 1 : 0)
    try request.set(Curl.CURLOPT_MAXREDIRS, cast(s64, options.maxRedirects))
    try request.set(Curl.CURLOPT_REDIR_PROTOCOLS, secure ? Curl.CURLPROTO_HTTPS : allowed)
    try request.set(Curl.CURLOPT_NETRC, 0)
    try request.set(Curl.CURLOPT_HTTP09_ALLOWED, 0)
    try request.set(Curl.CURLOPT_NOSIGNAL, 1)
    try request.set(Curl.CURLOPT_TIMEOUT_MS, timeoutMs)
    try request.set(Curl.CURLOPT_CONNECTTIMEOUT_MS, timeoutMs)
    try request.set(Curl.CURLOPT_SSL_VERIFYPEER, 1)
    try request.set(Curl.CURLOPT_SSL_VERIFYHOST, 2)
    try request.set(Curl.CURLOPT_PROXY_SSL_VERIFYPEER, 1)
    try request.set(Curl.CURLOPT_PROXY_SSL_VERIFYHOST, 2)
    try request.set(Curl.CURLOPT_SUPPRESS_CONNECT_HEADERS, 1)

    // Origin headers, especially Authorization, do not belong on a proxy CONNECT request.
    try request.set(Curl.CURLOPT_HEADEROPT, Curl.CURLHEADER_SEPARATE)

    // Keep libcurl's system roots unless the caller supplies the standard CA overrides.
    let certFile = Env.variable("SSL_CERT_FILE")
    if not certFile.isEmpty()
    {
        try request.set(TextOption.CertificateFile, certFile.toString())
        try request.set(TextOption.ProxyFile, certFile.toString())
    }

    let certDirectory = Env.variable("SSL_CERT_DIR")
    if not certDirectory.isEmpty()
    {
        try request.set(TextOption.CertificateDirectory, certDirectory.toString())
        try request.set(TextOption.ProxyDirectory, certDirectory.toString())
    }
}

internal func requestNative(session: maybe *NativeSession,
                            host:          string,
                            port:          u16,
                            path:          string,
                            secure:        bool,
                            method:        Method,
                            options:       RequestOptions,
                            followsBySelf: bool)->Response fail
{
    let api = try ensureCurl()
    let url = try buildUrl(api, host, port, path, secure)

    var headers = HeaderList.create(api)
    for header in options.headers
    {
        // A semicolon sends an empty field; a colon-only libcurl entry removes a field.
        let text = header.value.count ? Format.toString("%: %", header.name, header.value) :
                   Format.toString("%;", header.name)
        try headers.add(text.toString())
    }

    var request = session ? try session.acquire(api) : try TransferHandle.create(api)
    defer
    {
        if session
        {
            session.release(ref request)
        }
    }

    try setConnectionOptions(ref request, secure, options)
    try request.set(TextOption.Url, url.toString())
    try request.set(TextOption.UserAgent, options.userAgent)
    if method == .Head
    {
        try request.set(Curl.CURLOPT_NOBODY, 1)
    }

    if method == .Post or method == .Put or method == .Patch or options.bodyReader
    {
        try request.set(Curl.CURLOPT_POST, 1)
        try request.set(Curl.CURLOPT_POSTFIELDSIZE_LARGE, cast(s64, options.requestBodyLength))
        if options.bodyReader
        {
            // A streamed body cannot be replayed if a reused connection turns out to be closed.
            try request.set(Curl.CURLOPT_FRESH_CONNECT, 1)
        }
    }

    if method != .Get and method != .Head and method != .Post
    {
        try request.set(TextOption.CustomRequest, methodName(method))
    }

    if options.cancellation
    {
        try request.set(Curl.CURLOPT_NOPROGRESS, 0)
    }

    var transfer = Transfer{options: ref options,
                            requestBodyRemaining: options.requestBodyLength,
                            request: ref request,
                            method: method,
                            followsBySelf: followsBySelf}

    // A callback that stops the transfer gives a more precise cause than libcurl's code.
    let code = request.perform(ref transfer, ref headers)
    switch transfer.failure
    {
    case .None:            try checkCurl(code)
    case .Overflow:        fail Errors.OverflowError{}
    case .MalformedHeader: fail NetworkError{"malformed HTTP response header", code: 0}
    case .Cancelled:       fail NetworkError{"HTTP response body handler stopped the transfer", code: Curl.CURLE_ABORTED_BY_CALLBACK}
    case .BodyRead:        fail NetworkError{"HTTP request body reader did not provide its declared length", code: Curl.CURLE_READ_ERROR}
    case .Aborted:         fail CancelledError{}
    }

    transfer.response.status = request.status()
    try resolveLocation(ref transfer.response)
    return #move transfer.response
}
