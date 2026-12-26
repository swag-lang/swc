#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core

// Owns a blocking TCP listener; it cannot be copied.
#[Swag.NoCopy]
struct TcpListener
{
    handle: u64
    open:   bool
}

impl TcpListener
{
    // Binds an IPv4 or IPv6 endpoint and starts listening for connections.
    //
    // Port zero selects an available port, which [[Net.TcpListener.localAddress]] returns.
    func listen(endpoint: SocketEndpoint, backlog = 16)->TcpListener fail
    {
        if backlog <= 0
        {
            fail Errors.BadParameterError{}
        }

        return {handle: try NativeSocket.listenTcp(endpoint, backlog), open: true}
    }

    // Binds an IPv4 endpoint and starts listening for connections.
    func listen(endpoint: Endpoint, backlog = 16)->TcpListener fail
    {
        return try .listen(endpoint.toSocketEndpoint(), backlog)
    }

    private mtd const checkOpen() fail
    {
        if not .open
        {
            fail Errors.BadParameterError{"TCP listener is closed"}
        }
    }

    // Closes the listener; repeated calls do nothing. A blocked `accept` is not guaranteed to wake.
    mtd close()
    {
        if .open
        {
            NativeSocket.close(.handle)
            .open = false
        }
    }

    // Closes the listener when this owner is dropped.
    mtd opDrop() { .close() }

    // Returns the bound local IPv4 address and port.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the listener is not open or is bound to an
    // IPv6 address; [[Net.TcpListener.localAddress]] accepts both families.
    mtd localEndpoint()->Endpoint fail
    {
        let endpoint = try .localAddress()
        if not endpoint.address.isIPv4()
        {
            fail Errors.BadParameterError{}
        }

        let bytes = endpoint.address.bytes
        return {address: [bytes[0], bytes[1], bytes[2], bytes[3]], port: endpoint.port}
    }

    // Returns the bound local IPv4 or IPv6 address and port.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the listener is not open.
    mtd localAddress()->SocketEndpoint fail
    {
        try .checkOpen()
        return try NativeSocket.localAddress(.handle)
    }

    // Blocks until a peer connects and returns an independently owned stream.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the listener is not open.
    mtd accept()->TcpStream fail
    {
        try .checkOpen()
        return {handle: try NativeSocket.accept(.handle), open: true}
    }
}
