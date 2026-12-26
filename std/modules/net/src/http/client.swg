#global public
#global namespace Http
#global #[Swag.StrictSafety]

using Core

// Issues a bounded HTTP or HTTPS GET to `host`, `port` and an absolute request `path`. For IPv6,
// pass the unbracketed address, such as `::1`; [[Net.Url.parseHttp]] returns it in this form.
//
// `path` must be absolute, fragment-free and already percent-encoded. HTTPS verifies the
// peer's certificate and host name using the platform trust store. On Linux, libcurl supplies
// system trust roots; `SSL_CERT_FILE` and `SSL_CERT_DIR` can override the CA file/directory.
// Linux needs `libcurl.so.4` with thread-safe initialization and asynchronous DNS support.
// Its proxy environment variables, including `NO_PROXY`, retain libcurl's native behavior.
// Redirects are returned without being followed unless `maxRedirects` is nonzero. Redirect
// following is GET-only, limited to HTTP and HTTPS, and HTTPS requests cannot downgrade to HTTP.
// Do not combine redirect following with Host, Authorization, Cookie, or Proxy-Authorization
// headers because those values could be sent to another origin. WinHTTP applies `timeoutMs` per phase,
// with coarse enforcement; Linux applies it to the whole transfer, including connection setup.
// Another thread can stop the synchronous operation through `cancellation`, which fails with
// [[Net.Http.CancelledError]]; see [[Net.Http.Cancellation]] for when it is noticed. With
// `decompress`, the request announces the codings of [[Net.Http.decodeBody]] unless the caller
// set `Accept-Encoding`, and `maxBodyBytes` bounds both the received and the decoded body.
// The result owns its body and includes non-success status codes. When `bodyHandler` is supplied,
// it receives body chunks during the transfer and `Response.body` remains empty. All final
// response headers are returned in received order, preserving duplicate names; `Response.location`
// contains the first Location value. Returning false
// stops the transfer and reports a network error. Invalid input, transport errors, a reached
// redirect limit, and responses exceeding limits fail without returning a partial result. Linux limits
// total response headers to 64 KiB and Location to 4096 bytes; Windows limits Location to
// 8192 bytes of UTF-16 storage. Linux transport failures use libcurl codes in [[Net.NetworkError]].
//
// ```swag
// #import("net")
// using Core, Net
//
// #main
// {
//     let target = try Url.parseHttp("https://example.com/")
//     let response = try Http.get(target.host, target.port, target.path, target.secure)
//     Console.println(response.status)
// }
// ```
func get(host: string, port: u16, path: string, secure = true, options: GetOptions = {})->Response fail
{
    try validateHttpRequest(host, port, path, options, false)
    return try transfer(null, host, port, path, secure, .Get, options, false)
}

// Issues a bounded POST with a request body produced incrementally by `bodyReader`.
//
// `requestBodyLength` is exact; the reader must provide that many bytes. The callback receives
// writable chunks and its state is borrowed for the duration of the call. A missing reader is
// valid only for an empty body. POST requests do not follow redirects; `maxRedirects` must be
// zero. Response handling, certificate validation, timeouts, and cancellation follow
// [[Net.Http.get]].
func post(host: string, port: u16, path: string, secure = true, options: PostOptions = {})->Response fail
{
    try validateHttpRequest(host, port, path, options, true)
    if options.requestBodyLength > Swag.U32.Max or
       (options.requestBodyLength != 0 and not options.bodyReader)
    {
        fail Errors.BadParameterError{}
    }

    return try transfer(null, host, port, path, secure, .Post, options, false)
}

// Sends one validated request, and decodes its body when the options ask for it.
internal func transfer(session: maybe *NativeSession,
                       host: string,
                       port: u16,
                       path: string,
                       secure: bool,
                       method: Method,
                       options: RequestOptions,
                       followsBySelf: bool)->Response fail
{
    if options.cancellation and options.cancellation.isCancelled()
    {
        fail CancelledError{}
    }

    if not options.decompress
    {
        return try requestNative(session, host, port, path, secure, method, options, followsBySelf)
    }

    var effective = options
    var announced = false
    for header in options.headers where isSameName(header.name, "accept-encoding")
    {
        announced = true
    }

    if not announced
    {
        effective.headers.add({name: "Accept-Encoding", value: AcceptedEncodings})
    }

    var response = try requestNative(session, host, port, path, secure, method, effective, followsBySelf)
    try decodeBody(ref response, options.maxBodyBytes)
    return response
}

internal func validateHttpRequest(host: string, port: u16, path: string, options: GetOptions, hasRequestBody: bool) fail
{
    let followsRedirects = options.maxRedirects > 0
    if host.count == 0 or
       port == 0 or
       not isRequestTarget(path) or
       options.timeoutMs == 0 or
       options.timeoutMs > Swag.S32.Max or
       options.maxRedirects > 10 or
       (hasRequestBody and followsRedirects) or
       (options.decompress and options.bodyHandler) or
       hasControlByte(host) or
       Utf8.contains(host, ' '_u8) or
       hasControlByte(options.userAgent)
    {
        fail Errors.BadParameterError{}
    }

    for header in options.headers
    {
        if not isToken(header.name) or hasControlByte(header.value)
        {
            fail Errors.BadParameterError{}
        }

        // The native clients write these fields from the length of the body.
        if hasRequestBody and
           (isSameName(header.name, "content-length") or isSameName(header.name, "transfer-encoding"))
        {
            fail Errors.BadParameterError{}
        }

        // A redirect could carry these values to another origin.
        if followsRedirects and
           (isSameName(header.name, "host") or
            isSameName(header.name, "authorization") or
            isSameName(header.name, "cookie") or
            isSameName(header.name, "proxy-authorization"))
        {
            fail Errors.BadParameterError{}
        }
    }
}
