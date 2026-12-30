#global private

using Core

struct HttpServerFixture
{
    late listener: *TcpListener
    request:       String
    response:      string
}

struct HttpRedirectFixture
{
    late listener: *TcpListener
}

struct HttpTimeoutFixture
{
    late listener:        *TcpListener
    late requestFinished: *Sync.Event
    received:             bool
}

struct HttpPostServerFixture
{
    server:       *Http.Server
    body:         String
    bodyRejected: bool
}

struct HttpResponseHeadersFixture
{
    server: *Http.Server
}

func serveHttpPost(thread: *const Threading.Thread)
{
    let fixture    = cast(*HttpPostServerFixture, unwrap thread.userParam)
    var connection = expect fixture.server.accept()
    let request    = expect connection.readRequest()
    Swag.require(request.method == "POST")
    fixture.body = String.from(cast(string, request.body.toSlice()))
    expect connection.respond(200, cast([..] const u8, "received"))
}

func serveHttpResponseHeaders(thread: *const Threading.Thread)
{
    let fixture    = cast(*HttpResponseHeadersFixture, unwrap thread.userParam)
    var connection = expect fixture.server.accept()
    discard expect connection.readRequest()
    let headers: [3] Http.Header = [{name: "X-Reply", value: "first"},
                                    {name: "X-Reply", value: "second"},
                                    {name: "Set-Cookie", value: "a=1"}]
    expect connection.respond(200, cast([..] const u8, "headers"), headers)
}

func rejectShortHttpPost(thread: *const Threading.Thread)
{
    let fixture    = cast(*HttpPostServerFixture, unwrap thread.userParam)
    var connection = expect fixture.server.accept()
    var error: Swag.Error
    discard catch connection.readRequest() into error
    fixture.bodyRejected = error.value() is Errors.InvalidFormatError or error.value() is NetworkError
}

func serveHttp(thread: *const Threading.Thread)
{
    let fixture = cast(*HttpServerFixture, unwrap thread.userParam)
    var stream  = expect fixture.listener.accept()
    var buffer: [1024] u8
    while Utf8.indexOf(fixture.request.toString(), "\r\n\r\n") == Swag.U64.Max
    {
        let count = expect stream.read(buffer)
        if count == 0
        {
            return
        }

        fixture.request += cast(string, buffer[0 until count])
    }

    let response = cast([..] const u8, fixture.response)
    var written  = 0_u64
    while written < response.count
    {
        let count = expect stream.write(response[written to])
        if count == 0
        {
            return
        }

        written += count
    }
}

func serveHttpRedirect(thread: *const Threading.Thread)
{
    let fixture = cast(*HttpRedirectFixture, unwrap thread.userParam)
    for index in 2
    {
        var stream = expect fixture.listener.accept()
        var request: String
        var buffer:  [1024] u8
        while Utf8.indexOf(request.toString(), "\r\n\r\n") == Swag.U64.Max
        {
            let count = expect stream.read(buffer)
            if count == 0
            {
                return
            }

            request += cast(string, buffer[0 until count])
        }

        let response = index == 0 ?
                       "HTTP/1.1 302 Found\r\nLocation: /redirected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" :
                       "HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nredirected"
        let bytes   = cast([..] const u8, response)
        var written = 0_u64
        while written < bytes.count
        {
            let count = expect stream.write(bytes[written to])
            if count == 0
            {
                return
            }

            written += count
        }
    }
}

// Bounded redirect following works through the platform HTTP transport.
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = HttpRedirectFixture{listener: ref listener}
    var thread: Threading.Thread
    expect thread.init(ref serveHttpRedirect, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    let response = expect Http.get("127.0.0.1", endpoint.port, "/", false, {maxRedirects: 1})
    thread.wait()
    Swag.require(response.status == 200 and cast(string, response.body.toSlice()) == "redirected")
}

#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var fixture = HttpResponseHeadersFixture{server: ref server}
    var thread: Threading.Thread
    expect thread.init(ref serveHttpResponseHeaders, ref fixture)
    expect thread.start()

    let endpoint = expect server.localAddress()
    let response = expect Http.get("127.0.0.1", endpoint.port, "/", false)
    thread.wait()
    Swag.require(response.status == 200 and cast(string, response.body.toSlice()) == "headers")
    var replies: Array!{String}
    var cookie = false
    for header in response.headers
    {
        if header.name == "X-Reply"
        {
            replies.add(header.value)
        }

        if header.name == "Set-Cookie" and header.value == "a=1"
        {
            cookie = true
        }
    }

    Swag.require(replies.count == 2 and replies[0] == "first" and replies[1] == "second")
    Swag.require(cookie)
}

#test
{
    let response = "HTTP/1.1 302 Found\r\nLocation: /first\r\nLocation: /second\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = HttpServerFixture{listener: ref listener, response: response}
    var thread: Threading.Thread
    expect thread.init(ref serveHttp, ref fixture)
    expect thread.start()

    let endpoint = expect listener.localEndpoint()
    let result   = expect Http.get("127.0.0.1", endpoint.port, "/", false)
    thread.wait()
    Swag.require(result.location == "/first")
    var locations: Array!{String}
    for header in result.headers where header.name.count == 8 and
                                       Utf8.indexOf(header.name, "Location", 0, .Latin1NoCase) == 0
    {
        locations.add(header.value)
    }

    Swag.require(locations.count == 2)
    Swag.require(locations[0] == "/first" and locations[1] == "/second")
}

// Request validation rejects missing body readers and caller-supplied transfer framing.
#test
{
    requireError(try Http.post("localhost", 80, "/", false, {requestBodyLength: 1}), Errors.BadParameterError)

    var options: Http.PostOptions
    options.headers.add({name: "Content-Length", value: "1"})
    requireError(try Http.post("localhost", 80, "/", false, options), Errors.BadParameterError)
}

// Keep-alive serves a bounded second request and closes at the configured request limit.
#test
{
    var invalid: Swag.Error
    discard catch Http.Server.listen({address: [127, 0, 0, 1], port: 0},
                                     {maxRequestsPerConnection: 2}) into invalid
    Swag.require(invalid.value() is Errors.BadParameterError)

    var options      = Http.ServerOptions{maxRequestsPerConnection: 2, idleTimeoutMs: 1000}
    var server       = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0}, options)
    var client       = expect TcpStream.connect(expect server.localAddress())
    let firstRequest = cast([..] const u8,
                            "GET /one HTTP/1.1\r\nHost: localhost\r\nConnection: keep-alive\r\n\r\n")
    Swag.require(expect client.write(firstRequest) == firstRequest.count)

    var connection = expect server.accept()
    let first      = expect connection.readRequest()
    Swag.require(first.target == "/one")
    expect connection.respond(200, cast([..] const u8, "one"))

    var response: String
    var buffer:   [512] u8
    while Utf8.indexOf(response.toString(), "one") == Swag.U64.Max
    {
        let count = expect client.read(buffer)
        Swag.require(count > 0)
        response.append(cast(string, buffer[0 until count]))
    }

    Swag.require(Utf8.indexOf(response.toString(), "Connection: keep-alive") != Swag.U64.Max)

    let secondRequest = cast([..] const u8,
                             "GET /two HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
    Swag.require(expect client.write(secondRequest) == secondRequest.count)
    let second = expect connection.readRequest()
    Swag.require(second.target == "/two")
    expect connection.respond(200, cast([..] const u8, "two"))

    var finalResponse: String
    for
    {
        let count = expect client.read(buffer)
        if count == 0
        {
            break
        }

        finalResponse.append(cast(string, buffer[0 until count]))
    }

    Swag.require(Utf8.indexOf(finalResponse.toString(), "two") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(finalResponse.toString(), "Connection: close") != Swag.U64.Max)
}

// An idle persistent connection times out while waiting for its first request.
#test
{
    let options    = Http.ServerOptions{maxRequestsPerConnection: 2, idleTimeoutMs: 50}
    var server     = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0}, options)
    var client     = expect TcpStream.connect(expect server.localAddress())
    var connection = expect server.accept()
    requireError(try connection.readRequest(), NetworkError)
}

// Sends one request to a peer that accepts it and stays silent. Returns whether the request reached
// the peer, which a timeout as short as `timeoutMs` does not guarantee on a busy machine.
func requestSilentPeer(timeoutMs: u32, error: *Swag.Error)->bool
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var requestFinished: Sync.Event
    requestFinished.init(manual: false)
    var fixture = HttpTimeoutFixture{listener: ref listener, requestFinished: ref requestFinished}

    func stallHttp(thread: *const Threading.Thread)
    {
        let peer   = cast(*HttpTimeoutFixture, unwrap thread.userParam)
        var stream = expect peer.listener.accept()
        var buffer: [1024] u8

        // A client that gave up before sending closes its connection.
        catch
        {
            peer.received = (try stream.read(buffer)) > 0
        }

        peer.requestFinished.wait()
    }

    var thread: Threading.Thread
    expect thread.init(ref stallHttp, ref fixture)
    expect thread.start()
    var caught: Swag.Error
    discard catch Http.get("127.0.0.1", endpoint.port, "/", false, {timeoutMs: timeoutMs}) into caught
    deref error = caught
    requestFinished.signal()

    // Releases the peer when the client gave up before connecting. It is queued behind a client that did.
    var release = expect TcpStream.connect(endpoint)
    release.close()
    thread.wait()
    return fixture.received
}

// A peer that accepts a connection but never sends a response reaches the receive timeout.
#test
{
    var error: Swag.Error
    var timeoutMs = 100_u32
    Threading.waitUntil("a request that times out reaches its silent peer", func|ref error, ref timeoutMs|()->bool
    {
        let received = requestSilentPeer(timeoutMs, ref error)
        timeoutMs *= 2
        return received
    })

    Swag.require(error.value() is NetworkError)
    if error.value() is NetworkError as networkError
    {
        #static if #os == Swag.TargetOs.Windows
        {
            Swag.require(networkError.code == 12002)
        }     // ERROR_WINHTTP_TIMEOUT
        else
        {
            Swag.require(networkError.code == Curl.CURLE_OPERATION_TIMEDOUT)
        }
    }
}

// POST request bytes are read incrementally and carry an exact content length.
#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var fixture = HttpPostServerFixture{server: ref server}
    var thread: Threading.Thread
    expect thread.init(ref serveHttpPost, ref fixture)
    expect thread.start()

    var requestBytes: String
    for _ in 20000
    {
        requestBytes.append(cast(u8, 'x'))
    }

    var requestBody = HttpRequestBodyFixture{body: #move requestBytes}
    let endpoint    = expect server.localAddress()
    let response    = expect Http.post("127.0.0.1", endpoint.port, "/upload", false, {requestBodyLength: requestBody.body.count,
                                                                                      bodyReader: ref supplyHttpRequestBody,
                                                                                      requestContext: ref requestBody})
    thread.wait()
    Swag.require(response.status == 200 and cast(string, response.body.toSlice()) == "received")
    Swag.require(fixture.body.toString() == requestBody.body.toString())
    Swag.require(requestBody.offset == requestBody.body.count)
    Swag.require(requestBody.calls > 1)
}

// A request body reader that ends early fails instead of sending a shorter body silently.
#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var fixture = HttpPostServerFixture{server: ref server}
    var thread: Threading.Thread
    expect thread.init(ref rejectShortHttpPost, ref fixture)
    expect thread.start()

    var requestBody: HttpRequestBodyFixture
    let endpoint = expect server.localAddress()
    var error:       Swag.Error
    discard catch Http.post("127.0.0.1", endpoint.port, "/upload", false, {requestBodyLength: 1, bodyReader: ref supplyHttpRequestBody, requestContext: ref requestBody}) into error
    thread.wait()
    Swag.require(error.value() is NetworkError)
    Swag.require(fixture.bodyRejected)
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var server   = HttpServerFixture{listener: ref listener,
                                     response: "HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\nstreamed"}
    var thread: Threading.Thread
    expect thread.init(ref serveHttp, ref server)
    expect thread.start()

    var received = HttpBodyFixture{proceed: true}
    let response = expect Http.get("127.0.0.1", endpoint.port, "/", false, {bodyHandler: ref receiveHttpBody, bodyContext: ref received})
    thread.wait()
    Swag.require(response.status == 200 and response.body.isEmpty())
    Swag.require(received.body.toString() == "streamed" and received.calls > 0)
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var server   = HttpServerFixture{listener: ref listener,
                                     response: "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\ndata"}
    var thread: Threading.Thread
    expect thread.init(ref serveHttp, ref server)
    expect thread.start()

    var received = HttpBodyFixture{proceed: false}
    var error: Swag.Error
    discard catch Http.get("127.0.0.1", endpoint.port, "/", false, {bodyHandler: ref receiveHttpBody, bodyContext: ref received}) into error
    thread.wait()
    Swag.require(error.value() is NetworkError)
    Swag.require(received.body.toString() == "data")
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = HttpServerFixture{listener: ref listener, response: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello"}
    var thread: Threading.Thread
    expect thread.init(ref serveHttp, ref fixture)
    expect thread.start()

    let headers: [2] Http.Header = [{name: "X-Test", value: "yes"}, {name: "X_Test", value: "also"}]
    var options: Http.GetOptions
    options.headers.add(headers)
    let response = expect Http.get("127.0.0.1", endpoint.port, "/films?title=hello", false, options)
    thread.wait()
    Swag.require(response.status == 200 and cast(string, response.body.toSlice()) == "hello")
    Swag.require(Utf8.indexOf(fixture.request.toString(), "GET /films?title=hello HTTP/1.1") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(fixture.request.toString(), "X-Test: yes") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(fixture.request.toString(), "X_Test: also") != Swag.U64.Max)
}

#test
{
    let headers: [1] Http.Header = [{name: "X-Test", value: "good\r\nInjected: yes"}]
    var options: Http.GetOptions
    options.headers.add(headers)
    requireError(try Http.get("127.0.0.1", 80, "/", false, options))
}

#test
{
    requireError(try Http.get("127.0.0.1", 80, "/resource#fragment", false), Errors.BadParameterError)
}

#test
{
    var getOptions: Http.GetOptions
    getOptions.maxRedirects = 11
    requireError(try Http.get("127.0.0.1", 80, "/", false, getOptions), Errors.BadParameterError)

    var postOptions: Http.PostOptions
    postOptions.maxRedirects = 1
    requireError(try Http.post("127.0.0.1", 80, "/", false, postOptions), Errors.BadParameterError)
}

#test
{
    for path in ["/truncated%", "/truncated%2", "/bad%GG", "/café"]
    {
        requireError(try Http.get("127.0.0.1", 1, path, false), Errors.BadParameterError)
    }
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = HttpServerFixture{listener: ref listener, response: "HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\n123456"}
    var thread: Threading.Thread
    expect thread.init(ref serveHttp, ref fixture)
    expect thread.start()

    var error: Swag.Error
    discard catch Http.get("127.0.0.1", endpoint.port, "/", false, {maxBodyBytes: 5}) into error
    thread.wait()
    Swag.require(error.value() is Errors.OverflowError)
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = HttpServerFixture{listener: ref listener, response: "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"}
    var thread: Threading.Thread
    expect thread.init(ref serveHttp, ref fixture)
    expect thread.start()

    let response = expect Http.get("127.0.0.1", endpoint.port, "/", false)
    thread.wait()
    Swag.require(response.status == 302 and response.body.isEmpty())
    Swag.require(response.location == "http://127.0.0.1:1/")
}

// The HTTP server parses a bounded request body and sends a complete response.
#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8,
                       "POST /submit HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nX-Mode: test\r\n\r\ndata")
    Swag.require(expect client.write(request) == request.count)
    var connection = expect server.accept()
    let parsed     = expect connection.readRequest()
    Swag.require(parsed.method == "POST" and parsed.target == "/submit")
    Swag.require(parsed.body.count == 4 and cast(string, parsed.body.toSlice()) == "data")
    Swag.require(parsed.headers.count == 3 and parsed.headers[2].name == "X-Mode")
    expect connection.respond(201, cast([..] const u8, "created"))
    var response: String
    var buffer:   [256] u8
    for
    {
        let count = expect client.read(buffer)
        if count == 0
        {
            break
        }

        response.append(cast(string, buffer[0 until count]))
    }

    Swag.require(Utf8.indexOf(response.toString(), "HTTP/1.1 201 Created") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(response.toString(), "created") != Swag.U64.Max)
    Swag.require(expect client.read(buffer) == 0)
}

#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8, "HEAD / HTTP/1.1\r\nHost: localhost\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)

    var connection = expect server.accept()
    let parsed     = expect connection.readRequest()
    Swag.require(parsed.method == "HEAD")
    requireError(try connection.beginChunkedResponse(200), Errors.BadParameterError)
    expect connection.respond(200, cast([..] const u8, "payload"))

    var response: String
    var buffer:   [256] u8
    for
    {
        let count = expect client.read(buffer)
        if count == 0
        {
            break
        }

        response.append(cast(string, buffer[0 until count]))
    }

    let text = response.toString()
    let body = Utf8.indexOf(text, "\r\n\r\n")
    Swag.require(body != Swag.U64.Max)
    Swag.require(Utf8.indexOf(text, "Content-Length: 7\r\n") != Swag.U64.Max)
    Swag.require(text[body + 4 to].count == 0)
}

#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)

    var connection = expect server.accept()
    discard expect connection.readRequest()
    requireError(try connection.beginChunkedResponse(204), Errors.BadParameterError)
    requireError(try connection.respond(204, cast([..] const u8, "body")), Errors.BadParameterError)
    expect connection.respond(204, cast([..] const u8, ""))

    var response: String
    var buffer:   [256] u8
    for
    {
        let count = expect client.read(buffer)
        if count == 0
        {
            break
        }

        response.append(cast(string, buffer[0 until count]))
    }

    let text = response.toString()
    let body = Utf8.indexOf(text, "\r\n\r\n")
    Swag.require(body != Swag.U64.Max)
    Swag.require(Utf8.indexOf(text, "HTTP/1.1 204 No Content\r\n") == 0)
    Swag.require(Utf8.indexOf(text, "Content-Length:") == Swag.U64.Max)
    Swag.require(text[body + 4 to].count == 0)
}

#test
{
    for status in [205_u32, 304]
    {
        var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
        var client  = expect TcpStream.connect(expect server.localAddress())
        let request = cast([..] const u8, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        Swag.require(expect client.write(request) == request.count)

        var connection = expect server.accept()
        discard expect connection.readRequest()
        requireError(try connection.beginChunkedResponse(status), Errors.BadParameterError)

        let representation = status == 304 ? "selected" : ""
        if status == 205
        {
            requireError(try connection.respond(status, cast([..] const u8, "body")), Errors.BadParameterError)
        }

        expect connection.respond(status, cast([..] const u8, representation))
        var response: String
        var buffer:   [256] u8
        for
        {
            let count = expect client.read(buffer)
            if count == 0
            {
                break
            }

            response.append(cast(string, buffer[0 until count]))
        }

        let text = response.toString()
        let body = Utf8.indexOf(text, "\r\n\r\n")
        Swag.require(body != Swag.U64.Max)
        let contentLength = Format.toString("Content-Length: %\r\n", representation.count)
        Swag.require(Utf8.indexOf(text, contentLength) != Swag.U64.Max)
        Swag.require(text[body + 4 to].count == 0)
    }
}

// The server accepts chunked uploads and can stream a chunked response.
#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8,
                       "POST /chunks HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\nA\r\n0123456789\r\n1\r\n!\r\n0\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)
    var connection = expect server.accept()
    let parsed     = expect connection.readRequest()
    Swag.require(cast(string, parsed.body.toSlice()) == "0123456789!")
    expect connection.beginChunkedResponse(200)
    expect connection.writeBody(cast([..] const u8, "first"))
    expect connection.writeBody(cast([..] const u8, "second"))
    expect connection.finishResponse()
    var response: String
    var buffer:   [512] u8
    for
    {
        let count = expect client.read(buffer)
        if count == 0
        {
            break
        }

        response.append(cast(string, buffer[0 until count]))
    }

    Swag.require(Utf8.indexOf(response.toString(), "Transfer-Encoding: chunked") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(response.toString(), "5\r\nfirst\r\n") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(response.toString(), "6\r\nsecond\r\n") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(response.toString(), "0\r\n\r\n") != Swag.U64.Max)
}

// An HTTP/1.0 client cannot read chunks: the end of the connection ends its streamed response.
#test
{
    var server = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0},
                                           {maxRequestsPerConnection: 2, idleTimeoutMs: 2000})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8, "GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)
    var connection = expect server.accept()
    discard expect connection.readRequest()
    expect connection.beginChunkedResponse(200)
    expect connection.writeBody(cast([..] const u8, "first"))
    expect connection.writeBody(cast([..] const u8, "second"))
    expect connection.finishResponse()
    requireError(try connection.writeBody(cast([..] const u8, "third")), Errors.BadParameterError)
    connection.close()

    var response: String
    var buffer:   [512] u8
    for
    {
        let count = expect client.read(buffer)
        if count == 0
        {
            break
        }

        response.append(cast(string, buffer[0 until count]))
    }

    Swag.require(Utf8.indexOf(response.toString(), "Transfer-Encoding") == Swag.U64.Max)
    Swag.require(Utf8.endsWith(response.toString(), "Connection: close\r\n\r\nfirstsecond"))
}

// Ambiguous HTTP body framing is rejected before any body bytes are consumed.
#test
{
    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8,
                       "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)
    var connection = expect server.accept()
    requireError(try connection.readRequest(), Errors.InvalidFormatError)
}

// Malformed transfer framing and forbidden trailers fail before a request is returned.
#test
{
    let requests = [
        "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nx",
        "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0x1\r\n\r\nx",
        "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip\r\n\r\n",
        "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\nz\r\n",
        "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nContent-Length: 0\r\n\r\n"]
    for requestText in requests
    {
        var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
        var client  = expect TcpStream.connect(expect server.localAddress())
        let request = cast([..] const u8, requestText)
        Swag.require(expect client.write(request) == request.count)
        var connection = expect server.accept()
        requireError(try connection.readRequest(), Errors.InvalidFormatError)
    }
}

// HTTP/1.1 requires one non-empty Host field; HTTP/1.0 remains valid without it.
#test
{
    let invalidRequests = [
        "GET / HTTP/1.1\r\n\r\n",
        "GET / HTTP/1.1\r\nHost: first.example\r\nHost: second.example\r\n\r\n",
        "GET / HTTP/1.1\r\nHost:\r\n\r\n"]
    for requestText in invalidRequests
    {
        var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
        var client  = expect TcpStream.connect(expect server.localAddress())
        let request = cast([..] const u8, requestText)
        Swag.require(expect client.write(request) == request.count)
        var connection = expect server.accept()
        requireError(try connection.readRequest(), Errors.InvalidFormatError)
    }

    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8, "GET / HTTP/1.0\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)
    var connection = expect server.accept()
    let parsed     = expect connection.readRequest()
    Swag.require(parsed.version == "HTTP/1.0" and parsed.target == "/")
}

// Origin-form request targets reject whitespace, fragments, and incomplete percent escapes.
#test
{
    let invalidRequests = [
        "GET /path\tpart HTTP/1.1\r\nHost: localhost\r\n\r\n",
        "GET /path#fragment HTTP/1.1\r\nHost: localhost\r\n\r\n",
        "GET /path%2 HTTP/1.1\r\nHost: localhost\r\n\r\n"]
    for requestText in invalidRequests
    {
        var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
        var client  = expect TcpStream.connect(expect server.localAddress())
        let request = cast([..] const u8, requestText)
        Swag.require(expect client.write(request) == request.count)
        var connection = expect server.accept()
        requireError(try connection.readRequest(), Errors.InvalidFormatError)
    }

    var server  = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    var client  = expect TcpStream.connect(expect server.localAddress())
    let request = cast([..] const u8,
                       "GET /a/../encoded%2F?q=%2B HTTP/1.1\r\nHost: localhost\r\n\r\n")
    Swag.require(expect client.write(request) == request.count)
    var connection = expect server.accept()
    let parsed     = expect connection.readRequest()
    Swag.require(parsed.target == "/a/../encoded%2F?q=%2B")
}

// Closing an HTTP server releases its listening endpoint without changing accepted streams.
#test
{
    var server   = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect server.localAddress()
    server.close()
    server.close()
    requireError(try TcpStream.connect(endpoint), NetworkError)
}
