#global private
#global #[Swag.StrictSafety]

using Core

struct WebSocketServerFixture
{
    #[Swag.View]
    late listener: *Http.Server
}

struct WebSocketStatusFixture
{
    #[Swag.View]
    late listener: *TcpListener
    headers:       string     // Header lines added to the response, each with its CRLF.
}

// The thread of each server receives the address of the fixture that its test declares, and the test waits for the thread.
#[Swag.Trusted("Each test starts this thread with the address of a 'WebSocketStatusFixture' that outlives it")]
private func statusFixture(thread: *const Threading.Thread)->*WebSocketStatusFixture
{
    return cast(*WebSocketStatusFixture, unwrap thread.userParam)
}

#[Swag.Trusted("Each test starts this thread with the address of a 'WebSocketServerFixture' that outlives it")]
private func serverFixture(thread: *const Threading.Thread)->*WebSocketServerFixture
{
    return cast(*WebSocketServerFixture, unwrap thread.userParam)
}

func serveWebSocketCustomStatus(thread: *const Threading.Thread)
{
    let fixture = statusFixture(thread)
    var stream  = expect fixture.listener.accept()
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

    let requestText = request.toString()
    let keyOffset   = Utf8.indexOf(requestText, "Sec-WebSocket-Key: ")
    if keyOffset == Swag.U64.Max
    {
        return
    }

    let keyStart = keyOffset + "Sec-WebSocket-Key: ".count
    let keyEnd   = Utf8.indexOf(requestText, "\r\n", keyStart)
    if keyEnd == Swag.U64.Max
    {
        return
    }

    let accept   = expect webSocketAccept(requestText[keyStart until keyEnd])
    let response = Format.toString("HTTP/1.1 101 Web Socket Ready\r\nUpgrade: websocket\r\nSec-WebSocket-Accept:\t%\t\r\n%\r\n", accept, fixture.headers)
    discard expect stream.writeAll(cast([..] const u8, response))
}

func serveWebSocket(thread: *const Threading.Thread)
{
    let fixture    = serverFixture(thread)
    var connection = expect fixture.listener.accept()
    let request    = expect connection.readRequest()
    var socket     = expect connection.upgradeWebSocket(request)

    let first = expect socket.receiveFrame()
    Swag.require(first.opcode == .Text and not first.final and cast(string, first.payload.toSlice()) == "hel")
    let second = expect socket.receiveFrame()
    Swag.require(second.opcode == .Continuation and
                 second.final and
                 cast(string, second.payload.toSlice()) == "lo")
    let utf8First = expect socket.receiveFrame()
    Swag.require(utf8First.opcode == .Text and not utf8First.final and utf8First.payload[0] == 0xC3)
    let utf8Last = expect socket.receiveFrame()
    Swag.require(utf8Last.opcode == .Continuation and utf8Last.final and utf8Last.payload[0] == 0xA9)
    let extended = expect socket.receiveFrame()
    Swag.require(extended.opcode == .Binary and
                 extended.payload.count == 126 and
                 extended.payload[0] == 0x5A and
                 extended.payload[125] == 0x5A)
    let extended64 = expect socket.receiveFrame()
    Swag.require(extended64.opcode == .Binary and
                 extended64.payload.count == 65536 and
                 extended64.payload[0] == 0xA5 and
                 extended64.payload[65535] == 0xA5)

    expect socket.sendFrame(.Binary, cast([..] const u8, "OK"))
    expect socket.sendFrame(.Ping, cast([..] const u8, "?"))
    let pong = expect socket.receiveFrame()
    Swag.require(pong.opcode == .Pong and cast(string, pong.payload.toSlice()) == "?")

    let close = expect socket.receiveFrame()
    Swag.require(close.opcode == .Close and close.payload.count == 2)
    expect socket.sendFrame(.Ping, cast([..] const u8, "closing"))
    let closePong = expect socket.receiveFrame()
    Swag.require(closePong.opcode == .Pong and cast(string, closePong.payload.toSlice()) == "closing")
    expect socket.sendFrame(.Close, close.payload.toSlice())
    socket.close()
}

// The handshake accept value matches the RFC 6455 sample.
#test
{
    Swag.require(expect webSocketAccept("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    requireError(try webSocketAccept("dGhlIHNhbXBsZSBub25jZQ"), Errors.InvalidFormatError)
    var request: Http.ServerRequest
    requireError(try webSocketValidateUpgrade(request), Errors.InvalidFormatError)
}

// Connects to a server that adds `headers` to its upgrade response, and returns whether the client accepts it.
private func acceptsUpgradeHeaders(headers: string)->bool
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var fixture  = WebSocketStatusFixture{listener: ref listener, headers: headers}
    var thread: Threading.Thread
    expect thread.init(ref serveWebSocketCustomStatus, ref fixture)
    expect thread.start()

    var error: Swag.Error
    discard catch WebSocket.connect("127.0.0.1", expect listener.localEndpoint().port, "/socket") into error
    thread.wait()
    return error.isEmpty()
}

// The WebSocket client validates the 101 status code without requiring a fixed reason phrase.
//
// The `Connection` list may span several fields, and a server cannot choose what was not offered.
#test
{
    Swag.require(acceptsUpgradeHeaders("Connection: Upgrade\r\n"))
    Swag.require(acceptsUpgradeHeaders("Connection: keep-alive\r\nConnection: Upgrade\r\n"))
    Swag.require(not acceptsUpgradeHeaders("Connection: keep-alive\r\n"))
    Swag.require(not acceptsUpgradeHeaders("Connection: Upgrade\r\nSec-WebSocket-Protocol: chat\r\n"))
    Swag.require(not acceptsUpgradeHeaders("Connection: Upgrade\r\nSec-WebSocket-Extensions: permessage-deflate\r\n"))
}

// The client and server complete an upgrade and exchange masked, fragmented, and control frames.
#test
{
    var server   = expect Http.Server.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect server.localAddress()
    var fixture  = WebSocketServerFixture{listener: ref server}
    var thread: Threading.Thread
    expect thread.init(ref serveWebSocket, ref fixture)
    expect thread.start()

    var client = expect WebSocket.connect("localhost", endpoint.port, "/socket")
    let invalidUtf8: [1] u8 = [0xFF]
    requireError(try client.sendFrame(.Text, invalidUtf8), Errors.InvalidFormatError)
    let reservedCloseCode: [2] u8 = [3, 237]
    requireError(try client.sendFrame(.Close, reservedCloseCode), Errors.BadParameterError)
    expect client.sendFrame(.Text, cast([..] const u8, "hel"), false)
    expect client.sendFrame(.Continuation, cast([..] const u8, "lo"))
    let utf8First: [1] u8 = [0xC3]
    let utf8Last:  [1] u8 = [0xA9]
    expect client.sendFrame(.Text, utf8First, false)
    expect client.sendFrame(.Continuation, utf8Last)
    var extended: Array!{u8}
    extended.resize(126)
    for i in extended.count
    {
        extended[i] = 0x5A
    }

    expect client.sendFrame(.Binary, extended.toSlice())
    var extended64: Array!{u8}
    extended64.resize(65536)
    for i in extended64.count
    {
        extended64[i] = 0xA5
    }

    expect client.sendFrame(.Binary, extended64.toSlice())
    let response = expect client.receiveFrame()
    Swag.require(response.opcode == .Binary and cast(string, response.payload.toSlice()) == "OK")
    let ping = expect client.receiveFrame()
    Swag.require(ping.opcode == .Ping and cast(string, ping.payload.toSlice()) == "?")
    expect client.sendFrame(.Pong, ping.payload.toSlice())

    expect client.closeGracefully()
    Swag.require(not client.isOpen())
    thread.wait()
}

// A control frame may interleave with fragments, but a new message may not start among them.
#test
{
    var message: WebSocketMessage
    Swag.require(message.accepts(.Text) and message.accepts(.Ping) and not message.accepts(.Continuation))
    Swag.require(message.add(.Binary, [1, 2, 3], false))
    Swag.require(message.accepts(.Continuation) and message.accepts(.Close))
    Swag.require(not message.accepts(.Text) and not message.accepts(.Binary))

    // Only data frames count toward the size of the message.
    Swag.require(not message.overflows(.Continuation, 2, 5))
    Swag.require(message.overflows(.Continuation, 3, 5))
    Swag.require(not message.overflows(.Ping, 3, 5))
    Swag.require(message.add(.Continuation, [4, 5], true))
    Swag.require(message.accepts(.Text) and not message.overflows(.Text, 5, 5))
}

// A character may span two fragments, and a refused final fragment leaves the message unchanged.
#test
{
    var message: WebSocketMessage
    Swag.require(message.add(.Text, [0xC3], false))
    Swag.require(not message.add(.Continuation, [0xFF], true))
    Swag.require(message.accepts(.Continuation) and not message.accepts(.Text))
    Swag.require(message.add(.Continuation, [0xA9], true))
    Swag.require(message.accepts(.Text))
}

// Close payloads need a code allowed on the wire followed by valid UTF-8.
#test
{
    Swag.require(webSocketValidClosePayload([]))
    Swag.require(not webSocketValidClosePayload([3]))
    for code in [1000_u16, 1003, 1007, 1014, 3000, 4999]
    {
        Swag.require(webSocketValidClosePayload([cast(u8, code >> 8), cast(u8, code & 0xFF), 'x'_u8]))
        Swag.require(not webSocketValidClosePayload([cast(u8, code >> 8), cast(u8, code & 0xFF), 0xFF]))
    }

    for code in [0_u16, 999, 1004, 1006, 1015, 2999, 5000]
    {
        Swag.require(not webSocketValidClosePayload([cast(u8, code >> 8), cast(u8, code & 0xFF)]))
    }
}
