#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core

// One received datagram, with its sender and truncation status.
struct Datagram
{
    public
    {
        endpoint:  SocketEndpoint     // Sender address and port.
        count:     u64      // Bytes copied into the receive buffer.
        truncated: bool     // The datagram contained more bytes than the receive buffer.
    }
}

// Selects the local interface used when joining an IP multicast group.
struct MulticastOptions
{
    public
    {
        interfaceAddress: IpAddress = {}     // Local IPv4 interface address; zero selects the default.
        interfaceIndex:   u32     // IPv6 interface index; zero selects the default.
    }
}

// Owns a blocking UDP socket; it cannot be copied.
#[Swag.NoCopy]
struct DatagramSocket
{
    handle: u64
    open:   bool
}

impl DatagramSocket
{
    // Binds an IPv4 or IPv6 endpoint and returns an owned socket.
    //
    // A port of zero selects an available port, which [[Net.DatagramSocket.localAddress]] returns.
    func bind(endpoint: SocketEndpoint)->DatagramSocket fail
    {
        return {handle: try NativeSocket.bindUdp(endpoint), open: true}
    }

    // Binds an IPv4 endpoint.
    func bind(endpoint: Endpoint)->DatagramSocket fail => try .bind(endpoint.toSocketEndpoint())

    private mtd const checkOpen() fail
    {
        if not .open
        {
            fail Errors.BadParameterError{"UDP socket is closed"}
        }
    }

    // Returns whether this socket still owns a native handle.
    mtd const isOpen()->bool => .open

    // Closes the socket; repeated calls do nothing.
    mtd close()
    {
        if .open
        {
            NativeSocket.close(.handle)
            .open = false
        }
    }

    // Closes the socket when this owner is dropped.
    mtd opDrop() { .close() }

    // Enables or disables sending IPv4 broadcast datagrams on this socket.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed, or [[Net.NetworkError]]
    // when the system rejects the setting.
    mtd setBroadcast(enabled: bool) fail
    {
        try .checkOpen()
        try NativeSocket.setBroadcast(.handle, enabled)
    }

    // Sets the maximum blocking receive time in milliseconds; zero disables the timeout.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed, or [[Net.NetworkError]]
    // when the system rejects the setting.
    mtd setReadTimeout(timeoutMs: u32) fail
    {
        try .checkOpen()
        try NativeSocket.setReadTimeout(.handle, timeoutMs)
    }

    // Joins an IPv4 or IPv6 multicast group on the selected local interface.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed or the group or
    // interface is invalid, or [[Net.NetworkError]] when the system rejects the membership change.
    mtd joinMulticast(group: IpAddress, options: MulticastOptions = {}) fail
    {
        try .setMulticastMembership(group, options, true)
    }

    // Leaves a multicast group previously joined with the same address and interface.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed or the group or
    // interface is invalid, or [[Net.NetworkError]] when the system rejects the membership change.
    mtd leaveMulticast(group: IpAddress, options: MulticastOptions = {}) fail
    {
        try .setMulticastMembership(group, options, false)
    }

    private mtd const setMulticastMembership(group: IpAddress, options: MulticastOptions, join: bool) fail
    {
        try .checkOpen()

        // IPv4 multicast is 224.0.0.0/4 and IPv6 multicast is FF00::/8.
        let valid = group.isIPv4() ? group.bytes[0] & 0xF0 == 0xE0 and options.interfaceAddress.isIPv4() :
                    group.bytes[0] == 0xFF
        if not valid
        {
            fail Errors.BadParameterError{}
        }

        try NativeSocket.setMulticastMembership(.handle, group, options, join)
    }

    // Returns the bound IPv4 or IPv6 address and port.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed, or [[Net.NetworkError]]
    // when the system cannot read the local address.
    mtd localAddress()->SocketEndpoint fail
    {
        try .checkOpen()
        return try NativeSocket.localAddress(.handle)
    }

    // Sends one complete datagram. A zero-byte payload is valid.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed, or [[Net.NetworkError]]
    // when the system cannot send the datagram.
    mtd sendTo(endpoint: SocketEndpoint, bytes: [..] const u8)->u64 fail
    {
        try .checkOpen()
        let sent = try NativeSocket.sendTo(.handle, endpoint, bytes)
        if sent != bytes.count
        {
            fail NetworkError{"datagram send did not transfer the complete message", code: 0}
        }

        return sent
    }

    // Receives one datagram; oversized messages are truncated to `buffer.count` bytes.
    //
    // Fails with [[Core.Errors.BadParameterError]] when the socket is closed, or [[Net.NetworkError]]
    // when the system cannot receive a datagram.
    mtd receiveFrom(buffer: [..] u8)->Datagram fail
    {
        try .checkOpen()
        return try NativeSocket.receiveFrom(.handle, buffer)
    }
}
