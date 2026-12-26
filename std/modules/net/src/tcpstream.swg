#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core

// Owns a blocking TCP connection; it cannot be copied.
#[Swag.NoCopy]
struct TcpStream
{
    handle: u64
    open:   bool
}

impl TcpStream
{
    // Connects to an IPv4 or IPv6 endpoint, returning an owned blocking stream.
    func connect(endpoint: SocketEndpoint)->TcpStream fail
    {
        return {handle: try NativeSocket.connectTcp(endpoint), open: true}
    }

    // Connects to an IPv4 endpoint, returning an owned blocking stream.
    func connect(endpoint: Endpoint)->TcpStream fail => try .connect(endpoint.toSocketEndpoint())

    private mtd const checkOpen() fail
    {
        if not .open
        {
            fail Errors.BadParameterError{"TCP stream is closed"}
        }
    }

    // Returns whether this stream still owns a connection.
    mtd const isOpen()->bool => .open

    // Closes the connection; repeated calls do nothing.
    mtd close()
    {
        if .open
        {
            NativeSocket.close(.handle)
            .open = false
        }
    }

    // Closes the connection when this owner is dropped.
    mtd opDrop() { .close() }

    // Stops sending bytes while keeping the receive side open.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd shutdownWrite() fail
    {
        try .checkOpen()
        try NativeSocket.shutdownWrite(.handle)
    }

    // Reads up to `buffer.count` bytes; zero indicates EOF or an empty buffer.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd read(buffer: [..] u8)->u64 fail
    {
        try .checkOpen()
        return buffer.count ? try NativeSocket.receive(.handle, buffer) : 0
    }

    // Writes up to `buffer.count` bytes and returns the amount accepted by the host.
    //
    // A closed peer reports [[Net.NetworkError]] without raising SIGPIPE in the process.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd write(buffer: [..] const u8)->u64 fail
    {
        try .checkOpen()
        return buffer.count ? try NativeSocket.send(.handle, buffer) : 0
    }

    // Reads exactly `buffer.count` bytes, retrying partial reads.
    //
    // Returns zero for an empty buffer; EOF before the buffer is full fails with
    // [[Net.NetworkError]].
    #[Swag.Discardable]
    mtd readExact(buffer: [..] u8)->u64 fail
    {
        var total = 0_u64
        while total < buffer.count
        {
            let count = try .read(buffer[total to])
            if count == 0
            {
                fail NetworkError{"TCP stream ended before the requested bytes arrived", code: 0}
            }

            total += count
        }

        return total
    }

    // Writes all bytes, retrying partial writes.
    //
    // Returns zero for an empty buffer; a write that makes no progress fails with
    // [[Net.NetworkError]].
    #[Swag.Discardable]
    mtd writeAll(bytes: [..] const u8)->u64 fail
    {
        var total = 0_u64
        while total < bytes.count
        {
            let count = try .write(bytes[total to])
            if count == 0
            {
                fail NetworkError{"TCP stream stopped before all bytes were written", code: 0}
            }

            total += count
        }

        return total
    }

    // Enables or disables Nagle's algorithm for this connection.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd setNoDelay(enabled: bool) fail
    {
        try .checkOpen()
        try NativeSocket.setNoDelay(.handle, enabled)
    }

    // Enables or disables operating-system TCP keepalive probes for this connection.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd setKeepAlive(enabled: bool) fail
    {
        try .checkOpen()
        try NativeSocket.setKeepAlive(.handle, enabled)
    }

    // Sets the maximum blocking read time in milliseconds; zero disables the timeout.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd setReadTimeout(timeoutMs: u32) fail
    {
        try .checkOpen()
        try NativeSocket.setReadTimeout(.handle, timeoutMs)
    }

    // Sets the maximum blocking write time in milliseconds; zero disables the timeout.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the stream is not open.
    mtd setWriteTimeout(timeoutMs: u32) fail
    {
        try .checkOpen()
        try NativeSocket.setWriteTimeout(.handle, timeoutMs)
    }
}
