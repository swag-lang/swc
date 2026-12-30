#global #[Swag.StrictSafety]
#global public

using Core

// The RFC 6455 frame kinds supported by [[Net.WebSocket]].
enum WebSocketOpcode: u8
{
    Continuation = 0      // Continues a fragmented text or binary message.
    Text         = 1      // Carries a UTF-8 text message or fragment.
    Binary       = 2      // Carries a binary message or fragment.
    Close        = 8      // Starts or acknowledges the WebSocket closing handshake.
    Ping         = 9      // Requests a Pong control frame.
    Pong         = 10     // Replies to a Ping control frame.
}

// Limits the frame and reassembled message sizes accepted by a WebSocket peer.
struct WebSocketOptions
{
    public
    {
        maxFrameBytes:   u64 = 16 * 1024 * 1024     // Maximum payload in one frame.
        maxMessageBytes: u64 = 64 * 1024 * 1024     // Maximum payload across fragments in one message.
    }
}

// A received WebSocket frame; fragments and control frames remain visible to the caller.
struct WebSocketFrame
{
    public
    {
        opcode:  WebSocketOpcode     // Frame kind.
        final:   bool                // Whether this is the last frame in the message.
        payload: Array!{u8}          // Unmasked frame payload.
    }
}

internal enum WebSocketSide: u8
{
    Client = 0
    Server = 1
}

// Follows the fragments of the message travelling in one direction.
internal struct WebSocketMessage
{
    active:       bool                // More fragments are expected.
    opcode:       WebSocketOpcode     // Kind of the message, given by its first frame.
    bytes:        u64                 // Payload bytes of its frames so far.
    private text: Array!{u8}          // Text received so far, because a fragment may end inside a character.
}

// Owns a blocking WebSocket connection established with an HTTP/1.1 upgrade.
#[Swag.NoCopy]
struct WebSocket
{
    stream:  TcpStream
    side:    WebSocketSide
    options: WebSocketOptions
    reader:  Http.MessageReader
    open:    bool

    private
    {
        sending:   WebSocketMessage
        receiving: WebSocketMessage
    }
}

private const WebSocketGuid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

// The fields of the two first bytes of a frame, RFC 6455 section 5.2.
private const FinalFlag     = 0x80_u8
private const ReservedFlags = 0x70_u8
private const MaskFlag      = 0x80_u8
private const Length16      = 126_u8     // A 16-bit length follows.
private const Length64      = 127_u8     // A 64-bit length follows.

private const MaxControlBytes = 125_u64

internal func webSocketAccept(key: string)->String fail
{
    let decoded = try Base64.decode(key, 16)
    if decoded.count != 16 or Base64.encode(decoded.toSlice()) != key
    {
        fail Errors.InvalidFormatError{"invalid WebSocket key"}
    }

    var hash: Hash.Sha1
    var source = String.from(key)
    source += WebSocketGuid
    hash.update(cast([..] const u8, source))
    let words = hash.finalize()
    var bytes: [20] u8
    for word, i in words
    {
        Math.writeBigEndian(bytes, i * 4, word)
    }

    return Base64.encode(bytes)
}

private func webSocketOpcode(raw: u8)->WebSocketOpcode fail
{
    switch raw
    {
    case 0:  return .Continuation
    case 1:  return .Text
    case 2:  return .Binary
    case 8:  return .Close
    case 9:  return .Ping
    case 10: return .Pong
    default: fail Errors.InvalidFormatError{"invalid WebSocket opcode"}
    }
}

private func isControl(opcode: WebSocketOpcode)->bool => cast(u8, opcode) >= 8

// Returns the value of the header `name` when it is present exactly once, otherwise an empty string.
private func singleHeader!{T}(headers: [..] const T, name: string)->string
{
    var result: string = ""
    var count:  u32
    for header in headers where Http.isSameName(header.name.toString(), name)
    {
        result = header.value.toString()
        count  += 1
    }

    return count == 1 ? result : ""
}

// Returns whether the list that all the headers `name` make together contains `token`.
private func headersContain!{T}(headers: [..] const T, name, token: string)->bool
{
    for header in headers where Http.isSameName(header.name.toString(), name)
    {
        if Http.listContains(header.value.toString(), token)
        {
            return true
        }
    }

    return false
}

internal func webSocketValidateUpgrade(request: Http.ServerRequest)->String fail
{
    if request.method != "GET" or request.version != "HTTP/1.1"
    {
        fail Errors.InvalidFormatError{"WebSocket upgrade requires HTTP/1.1 GET"}
    }

    let headers = request.headers.toSlice()
    let key     = singleHeader(headers, "Sec-WebSocket-Key")
    if not headersContain(headers, "Connection", "Upgrade") or
       not headersContain(headers, "Upgrade", "websocket") or
       singleHeader(headers, "Host").count == 0 or
       singleHeader(headers, "Sec-WebSocket-Version") != "13" or
       key.count == 0
    {
        fail Errors.InvalidFormatError{"incomplete WebSocket upgrade request"}
    }

    return try webSocketAccept(key)
}

internal func webSocketValidClosePayload(payload: [..] const u8)->bool
{
    if payload.count == 0
    {
        return true
    }

    if payload.count == 1
    {
        return false
    }

    // Codes 1004 to 1006 and 1015 are reserved and must not travel in a frame.
    let code  = Math.readBigEndian!{u16}(payload, 0)
    let valid = (code >= 1000 and code <= 1003) or
                (code >= 1007 and code <= 1014) or
                (code >= 3000 and code <= 4999)
    return valid and Utf8.isValid(payload[2 to])
}

impl WebSocketMessage
{
    // Returns whether a frame of this kind may come next: control frames may interleave with fragments.
    mtd const accepts(opcode: WebSocketOpcode)->bool
    {
        return isControl(opcode) or .active == (opcode == .Continuation)
    }

    // Returns whether `count` more payload bytes would take the message over `maxBytes`.
    mtd const overflows(opcode: WebSocketOpcode, count, maxBytes: u64)->bool
    {
        let current = .active ? .bytes : 0
        return not isControl(opcode) and count > maxBytes - Math.min(maxBytes, current)
    }

    // Adds an accepted frame and returns false, changing nothing, when it ends an invalid UTF-8 text.
    mtd add(opcode: WebSocketOpcode, payload: [..] const u8, final: bool)->bool
    {
        if isControl(opcode)
        {
            return true
        }

        if opcode == .Text and final
        {
            return Utf8.isValid(payload)
        }

        if opcode != .Continuation
        {
            .opcode = opcode
            .bytes  = 0
            .text.clear()
        }

        if .opcode == .Text
        {
            let previous = .text.count
            .text.add(payload)
            if final and not Utf8.isValid(.text.toSlice())
            {
                .text.resize(previous)
                return false
            }
        }

        .bytes  += payload.count
        .active = not final
        return true
    }
}

impl WebSocket
{
    private mtd readExact(buffer: [..] u8) fail
    {
        if not try .reader.readExact(ref .stream, buffer)
        {
            fail NetworkError{"WebSocket peer closed the connection", code: 0}
        }
    }

    private mtd readInteger!{T}()->T fail
    {
        var bytes: [#sizeof(T)] u8
        try .readExact(bytes)
        return Math.readBigEndian!{T}(bytes, 0)
    }

    private mtd readUpgradeLine()->String fail
    {
        const MaxLineBytes = 8192_u64
        var line: String
        if not try .reader.readLine(ref .stream, MaxLineBytes, ref line)
        {
            fail NetworkError{"WebSocket peer closed the connection", code: 0}
        }

        return line
    }

    // Returns whether this socket still owns a connection.
    mtd const isOpen()->bool => .open

    // Closes the connection; repeated calls do nothing.
    mtd close()
    {
        if .open
        {
            .stream.close()
            .open = false
        }
    }

    // Closes the connection when the owner is dropped.
    mtd opDrop() { .close() }

    // Sends one frame, applying the client mask required by RFC 6455.
    mtd sendFrame(opcode: WebSocketOpcode, payload: [..] const u8, final: bool = true) fail
    {
        if not .open or payload.count > .options.maxFrameBytes
        {
            fail Errors.BadParameterError{}
        }

        if isControl(opcode) and (not final or payload.count > MaxControlBytes)
        {
            fail Errors.BadParameterError{}
        }

        if opcode == .Close and not webSocketValidClosePayload(payload)
        {
            fail Errors.BadParameterError{}
        }

        if not .sending.accepts(opcode)
        {
            fail Errors.BadParameterError{}
        }

        if .sending.overflows(opcode, payload.count, .options.maxMessageBytes)
        {
            fail Errors.OverflowError{"WebSocket message exceeds its configured limit"}
        }

        if not .sending.add(opcode, payload, final)
        {
            fail Errors.InvalidFormatError{"WebSocket text message is not valid UTF-8"}
        }

        if .side == .Server
        {
            try .sendHeader(opcode, payload.count, final, [])
            try .stream.writeAll(payload)
            return
        }

        var mask: [4] u8
        try Crypto.randomBytes(mask)
        try .sendHeader(opcode, payload.count, final, mask)

        var chunk:  [4096] u8
        var offset: u64
        while offset < payload.count
        {
            let length = Math.min(chunk.count, payload.count - offset)
            for i in length
            {
                chunk[i] = payload[offset + i] ^ mask[(offset + i) & 3]
            }

            try .stream.writeAll(chunk[until length])
            offset += length
        }
    }

    private mtd sendHeader(opcode: WebSocketOpcode, payloadBytes: u64, final: bool, mask: [..] const u8) fail
    {
        var header: [14] u8
        var count = 2_u64
        header[0] = (final ? FinalFlag : 0) | cast(u8, opcode)
        if payloadBytes < Length16
        {
            header[1] = cast(u8, payloadBytes)
        }
        else if payloadBytes <= Swag.U16.Max
        {
            header[1] = Length16
            Math.writeBigEndian(header, 2, cast(u16, payloadBytes))
            count += #sizeof(u16)
        }
        else
        {
            header[1] = Length64
            Math.writeBigEndian(header, 2, payloadBytes)
            count += #sizeof(u64)
        }

        if mask.count != 0
        {
            header[1] |= MaskFlag
            for byte in mask
            {
                header[count] = byte
                count         += 1
            }
        }

        try .stream.writeAll(header[until count])
    }

    // Sends a close frame, answers intervening pings, and waits for the peer's close frame.
    mtd closeGracefully(code: u16 = 1000, reason: string = "") fail
    {
        if reason.count > MaxControlBytes - #sizeof(u16) or not Utf8.isValid(cast([..] const u8, reason))
        {
            fail Errors.BadParameterError{}
        }

        var payload: Array!{u8}
        payload.add(cast(u8, code >> 8))
        payload.add(cast(u8, code & 0xFF))
        payload.add(cast([..] const u8, reason))

        try .sendFrame(.Close, payload.toSlice())
        for
        {
            let frame = try .receiveFrame()
            if frame.opcode == .Close
            {
                .close()
                return
            }

            if frame.opcode == .Ping
            {
                try .sendFrame(.Pong, frame.payload.toSlice())
                continue
            }

            if frame.opcode != .Pong
            {
                fail Errors.InvalidFormatError{"received a data frame during WebSocket close handshake"}
            }
        }
    }

    // Reads one frame and validates masking, control-frame, fragmentation, and size rules.
    mtd receiveFrame()->WebSocketFrame fail
    {
        if not .open
        {
            fail Errors.BadParameterError{}
        }

        var head: [2] u8
        try .readExact(head)
        if head[0] & ReservedFlags != 0
        {
            fail Errors.InvalidFormatError{"WebSocket extensions are not negotiated"}
        }

        let final  = head[0] & FinalFlag != 0
        let opcode = try webSocketOpcode(head[0] & 0x0F)
        let masked = head[1] & MaskFlag != 0
        if masked != (.side == .Server)
        {
            fail Errors.InvalidFormatError{"WebSocket frame has invalid masking for its peer"}
        }

        let length = try .readPayloadLength(head[1] & ~MaskFlag)
        if length > .options.maxFrameBytes
        {
            fail Errors.OverflowError{"WebSocket frame exceeds its configured limit"}
        }

        if isControl(opcode) and (not final or length > MaxControlBytes)
        {
            fail Errors.InvalidFormatError{"invalid WebSocket control frame"}
        }

        if not .receiving.accepts(opcode)
        {
            fail Errors.InvalidFormatError{"WebSocket frame does not continue the current message"}
        }

        if .receiving.overflows(opcode, length, .options.maxMessageBytes)
        {
            fail Errors.OverflowError{"WebSocket message exceeds its configured limit"}
        }

        var mask: [4] u8
        if masked
        {
            try .readExact(mask)
        }

        var result = WebSocketFrame{opcode: opcode, final: final}
        result.payload.resize(length)
        try .readExact(result.payload.toSlice())
        if masked
        {
            for i in length
            {
                result.payload[i] ^= mask[i & 3]
            }
        }

        if not .receiving.add(opcode, result.payload.toSlice(), final)
        {
            fail Errors.InvalidFormatError{"WebSocket text message is not valid UTF-8"}
        }

        if opcode == .Close and not webSocketValidClosePayload(result.payload.toSlice())
        {
            fail Errors.InvalidFormatError{"invalid WebSocket close payload"}
        }

        return result
    }

    // Reads the extended length that follows `shortLength`, which must need that many bytes.
    private mtd readPayloadLength(shortLength: u8)->u64 fail
    {
        var length = cast(u64, shortLength)
        var valid  = true
        if shortLength == Length16
        {
            length = try .readInteger!{u16}()
            valid  = length >= Length16
        }
        else if shortLength == Length64
        {
            length = try .readInteger!{u64}()
            valid  = length > Swag.U16.Max and length <= cast(u64, Swag.S64.Max)
        }

        if not valid
        {
            fail Errors.InvalidFormatError{"invalid WebSocket frame length"}
        }

        return length
    }

    // Starts a client WebSocket handshake and verifies the server's HTTP upgrade response.
    func connect(host: string, port: u16 = 80, path: string = "/", options: WebSocketOptions = {})->WebSocket fail
    {
        if host.count == 0 or
           path.count == 0 or
           path[0] != '/' or
           Utf8.indexOfAny(host, cast([..] const u8, "\r\n\0")) != Swag.U64.Max or
           Utf8.indexOfAny(path, cast([..] const u8, "\r\n \0")) != Swag.U64.Max
        {
            fail Errors.BadParameterError{}
        }

        var nonce: [16] u8
        try Crypto.randomBytes(nonce)
        let key = Base64.encode(nonce)

        var authority = Http.authorityHost(host)
        if port != 80
        {
            authority += Format.toString(":%", port)
        }

        var result  = WebSocket{stream: try connectAny(host, port), side: .Client, options: options, open: true}
        let request = Format.toString("GET % HTTP/1.1\r\nHost: %\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %\r\nSec-WebSocket-Version: 13\r\n\r\n", path, authority, key)
        try result.stream.writeAll(cast([..] const u8, request))
        try result.readUpgradeResponse(key.toString())
        return result
    }

    private func connectAny(host: string, port: u16)->TcpStream fail
    {
        var lastCode: s32
        for endpoint in try Dns.resolve(host, port)
        {
            var error: Swag.Error
            var stream = catch TcpStream.connect(endpoint) into error
            {
                if error.value() is NetworkError as networkError
                {
                    lastCode = networkError.code
                }

                continue
            }

            return #move stream
        }

        fail NetworkError{"could not connect to any resolved WebSocket address", code: lastCode}
    }

    private mtd readUpgradeResponse(key: string) fail
    {
        const MaxHeaderBytes = 64 * 1024_u64
        let status = try .readUpgradeLine()
        if not Utf8.startsWith(status, "HTTP/1.1 101 ")
        {
            fail Errors.InvalidFormatError{"server rejected the WebSocket upgrade"}
        }

        var headers: Array!{Http.ResponseHeader}
        var headerBytes = status.count + 2
        for
        {
            let line = try .readUpgradeLine()
            if line.isEmpty()
            {
                break
            }

            headerBytes += line.count + 2
            if headerBytes > MaxHeaderBytes
            {
                fail Errors.OverflowError{"WebSocket upgrade headers exceed the configured limit"}
            }

            let field = Http.splitField(line.toString())
            if field.name.count == 0
            {
                fail Errors.InvalidFormatError{"invalid WebSocket upgrade response header"}
            }

            headers.add({name: String.from(field.name), value: String.from(field.value)})
        }

        if not headersContain(headers.toSlice(), "Upgrade", "websocket") or
           not headersContain(headers.toSlice(), "Connection", "Upgrade") or
           singleHeader(headers.toSlice(), "Sec-WebSocket-Accept") != try webSocketAccept(key)
        {
            fail Errors.InvalidFormatError{"server returned an invalid WebSocket upgrade response"}
        }

        // The request offers neither, so RFC 6455 section 4.1 refuses a server that chooses one.
        for header in headers where Http.isSameName(header.name, "Sec-WebSocket-Protocol") or
                                    Http.isSameName(header.name, "Sec-WebSocket-Extensions")
        {
            fail Errors.InvalidFormatError{"server chose a WebSocket protocol or extension that was not offered"}
        }
    }
}
