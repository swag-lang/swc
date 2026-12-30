#global private

using Core

// One scripted answer of the fixture, and whether the server closes the connection after it.
struct ScriptedReply
{
    text:  string
    close: bool
}

// A loopback server that answers its requests in order and records what it received.
struct ScriptedServer
{
    late listener: *TcpListener
    replies:       [..] const ScriptedReply
    requests:      Array!{String}
    connections:   u32
}

func serveScript(thread: *const Threading.Thread)
{
    let fixture = cast(*ScriptedServer, unwrap thread.userParam)
    var stream: TcpStream
    var open    = false
    for ref reply in fixture.replies
    {
        var request: String
        for
        {
            if not open
            {
                stream = expect fixture.listener.accept()
                open   = true
                fixture.connections += 1
            }

            request = readRequest(ref stream)
            if not request.isEmpty()
            {
                break
            }

            open = false
        }

        fixture.requests.add(request)
        let bytes   = cast([..] const u8, reply.text)
        var written = 0_u64
        while written < bytes.count
        {
            let count = expect stream.write(bytes[written to])
            if count == 0
            {
                break
            }

            written += count
        }

        if reply.close
        {
            stream.close()
            open = false
        }
    }
}

// Reads one request with the body its Content-Length announces; empty when the peer closed.
func readRequest(stream: *TcpStream)->String
{
    var request: String
    var buffer:  [1024] u8
    for
    {
        let end = Utf8.indexOf(request.toString(), "\r\n\r\n")
        if end != Swag.U64.Max
        {
            var length = 0_u64
            let marker = "Content-Length: "
            let at     = Utf8.indexOf(request.toString(), marker, 0, .Latin1NoCase)
            if at != Swag.U64.Max
            {
                let rest = request[at + marker.count to]
                length = expect StrConv.toU64(rest[until Utf8.indexOf(rest, '\r')])
            }

            if request.count >= end + 4 + length
            {
                return request
            }
        }

        let count = expect stream.read(buffer)
        if count == 0
        {
            return {}
        }

        request += cast(string, buffer[0 until count])
    }
}

func hasText(text: String, part: string)->bool => Utf8.indexOf(text.toString(), part) != Swag.U64.Max

// Redirects are followed with their cookies on one reused connection.
#test
{
    let replies: [?] ScriptedReply = [
        {"HTTP/1.1 302 Found\r\nLocation: next page\r\nSet-Cookie: a=1\r\nContent-Length: 4\r\n\r\ngone", false},
        {"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone",                                              false},
        {"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nagain",                                             false}]
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = ScriptedServer{listener: ref listener, replies: replies}
    var thread: Threading.Thread
    expect thread.init(ref serveScript, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    let url      = Format.toString("http://127.0.0.1:%/dir/start#part", endpoint.port)
    scope
    {
        var jar:  Http.CookieJar
        var client = Http.Client{cookies: ref jar}
        const Body = "done"
        var storage: [Body.count] u8
        var body = HttpBodyFixture{body: storage, proceed: true}
        let first = expect client.request(url,
                                          options: {maxRedirects: 2,
                                                    bodyHandler: ref receiveHttpBody,
                                                    bodyContext: ref body})
        Swag.require(first.response.status == 200 and first.redirects == 1)
        Swag.require(body.text() == Body)
        Swag.require(first.url == Format.toString("http://127.0.0.1:%/dir/next%%20page#part", endpoint.port))

        let second = expect client.request(url)
        Swag.require(cast(string, second.response.body.toSlice()) == "again")
    }

    thread.wait()
    Swag.require(fixture.connections == 1)
    Swag.require(hasText(fixture.requests[0], "GET /dir/start HTTP/1.1"))
    Swag.require(not hasText(fixture.requests[0], "Cookie:"))
    Swag.require(hasText(fixture.requests[1], "GET /dir/next%20page HTTP/1.1"))
    Swag.require(hasText(fixture.requests[1], "Cookie: a=1"))
    Swag.require(hasText(fixture.requests[2], "Cookie: a=1"))
}

// Methods, a POST turned into a GET, and the headers that must not leave their origin.
#test
{
    var other   = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let away    = expect other.localEndpoint()
    var forward = Format.toString("HTTP/1.1 303 See Other\r\nLocation: http://127.0.0.1:%/there\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", away.port)

    let here: [?] ScriptedReply = [
        {"HTTP/1.1 204 No Content\r\n\r\n",                                                      false},
        {"HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\n",                                         true},
        {"HTTP/1.1 307 Temporary Redirect\r\nLocation: /kept\r\nContent-Length: 5\r\n\r\nmoved", true},
        {forward.toString(),                                                                     true}]
    let there: [?] ScriptedReply = [{"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", true}]

    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var first    = ScriptedServer{listener: ref listener, replies: here}
    var second   = ScriptedServer{listener: ref other, replies: there}
    var threads: [2] Threading.Thread
    expect threads[0].init(ref serveScript, ref first)
    expect threads[1].init(ref serveScript, ref second)
    expect threads[0].start()
    expect threads[1].start()

    let endpoint = expect listener.localEndpoint()
    let base     = Format.toString("http://127.0.0.1:%", endpoint.port)
    scope
    {
        var client: Http.Client
        let gone = expect client.request(Format.toString("%/item", base), .Delete)
        Swag.require(gone.response.status == 204)

        let head = expect client.request(Format.toString("%/item", base), .Head)
        Swag.require(head.response.body.isEmpty() and head.response.header("content-length") == "7")

        var body = HttpRequestBodyFixture{body: String.from("data")}
        var options: Http.RequestOptions
        options.maxRedirects      = 3
        options.requestBodyLength = 4
        options.bodyReader        = ref supplyHttpRequestBody
        options.requestContext    = ref body
        options.headers.add({name: "Authorization", value: "Bearer secret"})
        options.headers.add({name: "Proxy-Authorization", value: "Basic secret"})
        options.headers.add({name: "Host", value: "chosen.example"})
        options.headers.add({name: "Content-Type", value: "text/plain"})
        options.headers.add({name: "Content-Language", value: "en"})

        // A streamed body cannot be sent twice, so the 307 comes back to the caller.
        let kept = expect client.request(Format.toString("%/put", base), .Put, options)
        Swag.require(kept.response.status == 307 and kept.redirects == 0)
        Swag.require(cast(string, kept.response.body.toSlice()) == "moved")

        body.offset = 0
        let moved = expect client.request(Format.toString("%/post", base), .Post, options)
        Swag.require(moved.response.status == 200 and moved.redirects == 1)
    }

    threads[0].wait()
    threads[1].wait()
    Swag.require(hasText(first.requests[0], "DELETE /item HTTP/1.1"))
    Swag.require(hasText(first.requests[1], "HEAD /item HTTP/1.1"))
    Swag.require(hasText(first.requests[2], "PUT /put HTTP/1.1") and hasText(first.requests[2], "\r\n\r\ndata"))
    Swag.require(hasText(first.requests[3], "POST /post HTTP/1.1") and hasText(first.requests[3], "Bearer secret"))
    Swag.require(hasText(second.requests[0], "GET /there HTTP/1.1"))
    Swag.require(hasText(first.requests[3], "Host: chosen.example") and hasText(second.requests[0], "Host: 127.0.0.1"))
    for dropped in ["Authorization", "Content-Type", "Content-Language", "Content-Length"]
    {
        Swag.require(not hasText(second.requests[0], dropped), dropped)
    }
}

#test
{
    let replies: [?] ScriptedReply = [
        {"HTTP/1.1 302 Found\r\nLocation: /again\r\nContent-Length: 0\r\n\r\n", false},
        {"HTTP/1.1 302 Found\r\nLocation: /again\r\nContent-Length: 0\r\n\r\n", false},
        {"HTTP/1.1 302 Found\r\nLocation: /again\r\nContent-Length: 0\r\n\r\n", false}]
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = ScriptedServer{listener: ref listener, replies: replies}
    var thread: Threading.Thread
    expect thread.init(ref serveScript, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    scope
    {
        var client: Http.Client
        let url = Format.toString("http://127.0.0.1:%/", endpoint.port)
        requireError(try client.request(url, options: {maxRedirects: 1}), NetworkError)
        let returned = expect client.request(url)
        Swag.require(returned.response.status == 302 and returned.response.location == "/again")
        requireError(try client.request("ftp://example.com/"), Errors.InvalidFormatError)
        requireError(try client.request(url, options: {requestBodyLength: 1}), Errors.BadParameterError)
    }

    thread.wait()
}

struct CancelFixture
{
    listener:     *TcpListener
    cancellation: Http.Cancellation
    done:         *Sync.Event
}

// Accepts the request and cancels it. A transfer notices this while nothing moves, so the connection
// stays silent there. Windows looks between two native calls only, so a reply ends the one that waits.
func cancelDuringRequest(thread: *const Threading.Thread)
{
    let fixture = cast(*CancelFixture, unwrap thread.userParam)
    var stream  = expect fixture.listener.accept()
    discard readRequest(ref stream)
    fixture.cancellation.cancel()

    #static if #os == Swag.TargetOs.Windows
    {
        let reply = cast([..] const u8, "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
        discard expect stream.write(reply)
    }

    discard fixture.done.wait()
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var done     = Sync.Event.create()
    var fixture  = CancelFixture{listener: ref listener, done: ref done}
    var thread: Threading.Thread
    expect thread.init(ref cancelDuringRequest, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    var options  = Http.RequestOptions{timeoutMs: 20_000, cancellation: ref fixture.cancellation}
    var watch: Time.Stopwatch
    watch.start()
    requireError(try Http.get("127.0.0.1", endpoint.port, "/", false, options), Http.CancelledError)
    Swag.require(watch.elapsedMilliseconds() < 10_000)
    done.signal()
    thread.wait()

    // A raised value stops later requests before they connect.
    requireError(try Http.get("127.0.0.1", endpoint.port, "/", false, options), Http.CancelledError)
}

#test
{
    let replies: [?] ScriptedReply = [{"HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nxyz", true}]
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = ScriptedServer{listener: ref listener, replies: replies}
    var thread:  Threading.Thread
    expect thread.init(ref serveScript, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    let response = expect Http.get("127.0.0.1", endpoint.port, "/", false, {decompress: true})
    thread.wait()
    Swag.require(cast(string, response.body.toSlice()) == "xyz")
    Swag.require(hasText(fixture.requests[0], "Accept-Encoding: gzip, deflate, br, zstd"))
    requireError(try Http.get("127.0.0.1", endpoint.port, "/", false, {decompress: true, bodyHandler: ref receiveHttpBody}),
                 Errors.BadParameterError)
}

// The GitHub source asks its API for the latest release, and reports a refusal by its status.
#test
{
    const Body = #raw """{"tag_name":"v2.0","assets":[]}"""
    var found = Format.toString("HTTP/1.1 200 OK\r\nContent-Length: %\r\nConnection: close\r\n\r\n%", Body.count, Body)
    let replies: [?] ScriptedReply = [
        {found.toString(),                                                           true},
        {"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", true}]
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = ScriptedServer{listener: ref listener, replies: replies}
    var thread: Threading.Thread
    expect thread.init(ref serveScript, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    let api      = Format.toString("http://127.0.0.1:%", endpoint.port)
    let source   = GitHubReleases{owner: "someone", repository: "tool", tagPrefix: "v", apiUrl: api.toString()}
    let release  = expect latestGitHubRelease(source)
    Swag.require(release.version == "2.0" and release.assets.isEmpty())
    requireError(try latestGitHubRelease(source), NetworkError)

    thread.wait()
    Swag.require(hasText(fixture.requests[0], "GET /repos/someone/tool/releases/latest HTTP/1.1"))
}

// A download follows its redirect and is kept only when its size and digest hold.
#test
{
    const Digest = "BC4A71180870F7945155FBB02F4B0A2E3FAA2A62D6D31B7039013055ED19869A"
    const Wrong  = "0000000000000000000000000000000000000000000000000000000000000000"
    let replies: [?] ScriptedReply = [
        {"HTTP/1.1 302 Found\r\nLocation: /file\r\nContent-Length: 5\r\n\r\nmoved",  false},
        {"HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\npackage", true},
        {"HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\npackage", true},
        {"HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\npackage", true},
        {"HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\npackage", true},
        {"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", true}]
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = ScriptedServer{listener: ref listener, replies: replies}
    var thread: Threading.Thread
    expect thread.init(ref serveScript, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    let target   = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-download-%", Guid128.random()))
    defer discard catch File.delete(target)

    var asset: ReleaseAsset
    asset.name = "file"
    asset.url  = Format.toString("http://127.0.0.1:%/start", endpoint.port)
    asset.size = 7

    requireError(try downloadAsset(asset, target), Errors.InvalidFormatError)

    var received = 0_u64
    var options: DownloadOptions
    options.allowUnverified = true
    options.progress        = func|total = ref received|(count: u64, _: u64)
    {
        deref total = count
    }

    expect downloadAsset(asset, target, options)
    Swag.require(expect File.readAllText(target) == "package" and received == 7)
    expect File.delete(target)

    // The digest is compared whatever the case of its letters.
    asset.sha256 = Digest
    expect downloadAsset(asset, target)
    expect File.delete(target)
    asset.sha256 = Wrong
    requireError(try downloadAsset(asset, target), Errors.InvalidFormatError)
    asset.size = 8
    asset.sha256.clear()
    requireError(try downloadAsset(asset, target, options), Errors.InvalidFormatError)
    requireError(try downloadAsset(asset, target, options), NetworkError)
    Swag.require(not File.exists(target))
    thread.wait()
}
