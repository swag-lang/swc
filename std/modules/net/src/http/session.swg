#global #[Swag.StrictSafety]
#global public
#global namespace Http

using Core

// What [[Net.Http.Client.request]] received, and from where.
struct ClientResponse
{
    public
    {
        response:  Response     // The final response.
        url:       String       // The URL that gave it, against which its relative references resolve.
        redirects: u8           // The number of redirects followed to reach it.
    }
}

// A session of HTTP requests to absolute URLs, which reuses connections and follows redirects.
//
// Use one client for the requests that belong together, such as a page and its resources.
// Requests can run on several threads at once. The client must outlive them.
//
// ```swag
// #import("net")
// using Core, Net
//
// #main
// {
//     var jar: Http.CookieJar
//     var client = Http.Client{cookies: ref jar}
//     let page = try client.request("https://example.com/", options: {maxRedirects: 10, decompress: true})
//     Console.println(page.url)
//     Console.println(Http.parseContentType(page.response.header("content-type")).charset)
// }
// ```
#[Swag.NoCopy]
struct Client
{
    public
    {
        #[Swag.View]
        cookies: maybe *CookieJar     // Borrowed cookie state; without it, no cookie is kept or sent.
    }

    internal native: NativeSession
}

impl Client
{
    // Sends a request to an absolute HTTP or HTTPS URL, and returns the final response.
    //
    // `url` must be a valid URI: see [[Net.Url.escape]]. Its fragment is not sent, but is carried
    // to the result unless a redirect brings another one. `options` mean what they do for
    // [[Net.Http.get]], with these differences.
    //
    // At most `options.maxRedirects` redirects are followed, and one more fails; with zero, the
    // redirect response is returned. A 303 turns any method but `HEAD` into `GET`, as do a 301 or
    // 302 that answer a `POST`; the request body and its headers are then dropped. Otherwise the
    // method is kept, and a redirect that would need a streamed body again is returned instead.
    // HTTPS is never redirected to HTTP. Once a redirect leaves the origin of `url`, the
    // `Authorization` and `Cookie` headers of the caller are no longer sent.
    //
    // The jar gives the `Cookie` header of each request, unless the caller wrote one, and keeps
    // what every response sets. `GET` and `HEAD` take no body.
    mtd request(url: string, method = Method.Get, options: RequestOptions = {})->ClientResponse fail
    {
        var current  = try Url.parseReference(url)
        let original = try Url.parseHttp(url)

        var verb       = method
        var hasBody    = options.bodyReader != null or options.requestBodyLength != 0
        var leftOrigin = false
        var redirects: u8
        if (verb == .Get or verb == .Head) and hasBody
        {
            fail Errors.BadParameterError{}
        }

        if options.requestBodyLength > Swag.U32.Max or
           (options.requestBodyLength != 0 and not options.bodyReader) or
           options.maxRedirects > 10
        {
            fail Errors.BadParameterError{}
        }

        for
        {
            var address = current.toString()
            let target  = try Url.parseHttp(address)
            leftOrigin = leftOrigin or
                         target.secure != original.secure or
                         target.host != original.host or
                         target.port != original.port

            var response = try .requestHop(target, method, verb, leftOrigin, hasBody, options)
            if .cookies
            {
                for ref header in response.headers where isSameName(header.name.toString(), "set-cookie")
                {
                    .cookies.store(target, header.value.toString(), Time.Timestamp.utcNow())
                }
            }

            if options.maxRedirects == 0 or
               not isFollowedRedirect(response.status, ref response, verb, hasBody and options.bodyReader != null)
            {
                return {response: #move response, url: #move address, redirects: redirects}
            }

            if redirects == options.maxRedirects
            {
                fail NetworkError{"too many HTTP redirects", code: 0}
            }

            let location  = Url.escape(response.header("location"))
            let reference = try Url.parseReference(location)
            var resolved  = current.resolve(reference)
            if not resolved.hasFragment
            {
                resolved.fragment    = current.fragment
                resolved.hasFragment = current.hasFragment
            }

            let destination = resolved.toString()
            let following   = try Url.parseHttp(destination)
            if target.secure and not following.secure
            {
                fail NetworkError{"HTTPS redirect to HTTP refused", code: 0}
            }

            let next = redirectedMethod(response.status, verb)
            if next != verb
            {
                verb    = next
                hasBody = false
            }

            current   = #move resolved
            redirects += 1
        }
    }

    // Returns the `Cookie` value of the jar for `target`, or an empty string when the caller wrote its own.
    private mtd jarCookies(target: Url.HttpTarget, ownCookie: bool)->String
    {
        if .cookies and not ownCookie
        {
            return .cookies.header(target, Time.Timestamp.utcNow())
        }

        return {}
    }

    // Sends one of the requests that `options` need, without following a redirect.
    //
    // `verb` replaces the method that the caller asked for, and `leftOrigin` tells that `target`
    // is not of the origin that the caller wrote its credentials for.
    private mtd requestHop(target: Url.HttpTarget,
                           method,
                           verb: Method,
                           leftOrigin,
                           hasBody: bool,
                           options: RequestOptions)->Response fail
    {
        var hop = options
        hop.maxRedirects = 0
        hop.headers.clear()
        if not hasBody
        {
            hop.bodyReader        = null
            hop.requestBodyLength = 0
        }

        var ownCookie = false
        for header in options.headers
        {
            if leftOrigin and
               (isSameName(header.name, "authorization") or isSameName(header.name, "cookie"))
            {
                continue
            }

            if verb != method and
               (isSameName(header.name, "content-type") or
                isSameName(header.name, "content-length") or
                isSameName(header.name, "transfer-encoding"))
            {
                continue
            }

            ownCookie = ownCookie or isSameName(header.name, "cookie")
            hop.headers.add(header)
        }

        let cookie = .jarCookies(target, ownCookie)
        if not cookie.isEmpty()
        {
            hop.headers.add({name: "Cookie", value: cookie.toString()})
        }

        try validateHttpRequest(target.host, target.port, target.path, hop, hasBody)
        return try transfer(ref .native,
                            target.host,
                            target.port,
                            target.path,
                            target.secure,
                            verb,
                            hop,
                            options.maxRedirects != 0)
    }
}
