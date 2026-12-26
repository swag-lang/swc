#global #[Swag.StrictSafety]
#global internal
#global namespace Http

using Core

// Buffers the bytes received on a connection while HTTP lines and WebSocket frames are parsed.
//
// Each read returns false when the peer closes the connection first; the caller reports it in the
// terms of its own protocol.
struct MessageReader
{
    input:  [4096] u8
    offset: u64
    count:  u64
}

impl MessageReader
{
    private mtd fill(stream: *TcpStream)->bool fail
    {
        .offset = 0
        .count  = try stream.read(.input)
        return .count != 0
    }

    // Fills `buffer`, reading past the buffered bytes directly from the stream.
    mtd readExact(stream: *TcpStream, buffer: [..] u8)->bool fail
    {
        let buffered = Math.min(buffer.count, .count - .offset)
        Slice.copy(buffer[until buffered], .input[.offset until .offset + buffered])
        .offset += buffered

        var filled = buffered
        while filled < buffer.count
        {
            let received = try stream.read(buffer[filled to])
            if received == 0
            {
                return false
            }

            filled += received
        }

        return true
    }

    // Reads one line of at most `maxBytes` bytes, without its CRLF terminator, into `line`.
    mtd readLine(stream: *TcpStream, maxBytes: u64, line: *String)->bool fail
        where ends line.buffer
    {
        line.clear()
        var expectsLineFeed = false
        for
        {
            if .offset == .count and not try .fill(stream)
            {
                return false
            }

            let byte = .input[.offset]
            .offset += 1
            if expectsLineFeed
            {
                if byte != '\n'
                {
                    fail Errors.InvalidFormatError{"HTTP lines must end with CRLF"}
                }

                return true
            }

            if byte == '\r'
            {
                expectsLineFeed = true
                continue
            }

            if (byte < ' ' and byte != '\t') or byte == 0x7F
            {
                fail Errors.InvalidFormatError{"HTTP line contains a control character"}
            }

            if line.count == maxBytes
            {
                fail Errors.OverflowError{"HTTP headers exceed the configured limit"}
            }

            line.append(byte)
        }
    }
}
