#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace NativeSocket

using Core

/*
Berkeley socket calls behind the portable TCP, UDP and DNS types. Every function reports a failed
call as a [[Net.NetworkError]] carrying `errno`; callers check that their socket is open.
*/

alias AddressInfo = Linux.addrinfo

union Address
{
    generic:  Linux.sockaddr
    address4: Linux.sockaddr_in
    address6: Linux.sockaddr_in6
}

func toAddress(endpoint: SocketEndpoint)->Address
{
    var result: Address
    if endpoint.address.isIPv4()
    {
        result.address4.sin_family = cast(u16, Linux.AF_INET)
        result.address4.sin_port   = Linux.htons(endpoint.port)
        result.address4.sin_addr   = toInAddress(endpoint.address)
    }
    else
    {
        result.address6.sin6_family       = cast(u16, Linux.AF_INET6)
        result.address6.sin6_port         = Linux.htons(endpoint.port)
        result.address6.sin6_scope_id     = endpoint.address.scopeId
        result.address6.sin6_addr.s6_addr = endpoint.address.bytes
    }

    return result
}

func fromAddress(address: *const Linux.sockaddr)->SocketEndpoint fail
{
    switch cast(s32, address.sa_family)
    {
    case Linux.AF_INET:
        let ipv4   = cast(*const Linux.sockaddr_in, cast(*const void, address))
        let octets = cast([*] const u8, cast(*const void, ref ipv4.sin_addr))
        return {address: IpAddress.ipv4([octets[0], octets[1], octets[2], octets[3]]), port: Linux.ntohs(ipv4.sin_port)}

    case Linux.AF_INET6:
        let ipv6 = cast(*const Linux.sockaddr_in6, cast(*const void, address))
        return {address: IpAddress.ipv6(ipv6.sin6_addr.s6_addr, ipv6.sin6_scope_id), port: Linux.ntohs(ipv6.sin6_port)}

    default:
        fail NetworkError{"socket returned an unsupported address family", code: Linux.EAFNOSUPPORT}
    }
}

private func toInAddress(address: IpAddress)->Linux.in_addr
{
    return {s_addr: Linux.htonl(Math.readBigEndian!{u32}(address.bytes.buffer))}
}

private func addressLength(endpoint: SocketEndpoint)->u32
{
    return cast(u32, endpoint.address.isIPv4() ? #sizeof(Linux.sockaddr_in) : #sizeof(Linux.sockaddr_in6))
}

// Repeats `call` while a signal interrupts it and returns its result.
#[Swag.Macro, Swag.Discardable]
private func callSocket(call: #code->s64)->s64 fail
{
    for
    {
        let result = #inject(call)
        if result >= 0
        {
            return result
        }

        let code = Linux.errno()
        if code != Linux.EINTR
        {
            fail NetworkError{code: code}
        }
    }
}

private func open(endpoint: SocketEndpoint, kind, protocol: s32)->u64 fail
{
    let family = endpoint.address.isIPv4() ? Linux.AF_INET : Linux.AF_INET6
    return cast(u64, try callSocket(Linux.socket(family, kind | Linux.SOCK_CLOEXEC, protocol)))
}

private func bind(handle: u64, endpoint: SocketEndpoint) fail
{
    let address = toAddress(endpoint)
    try callSocket(Linux.bind(cast(s32, handle), ref address.generic, addressLength(endpoint)))
}

// An interrupted `connect` continues in the background: wait for it instead of repeating the call.
private func finishInterruptedConnect(handle: s32) fail
{
    var descriptor = Linux.pollfd{fd: handle, events: Linux.POLLOUT}
    try callSocket(Linux.poll(ref descriptor, 1, -1))

    var code: s32
    var size = cast(u32, #sizeof(s32))
    try callSocket(Linux.getsockopt(handle, Linux.SOL_SOCKET, Linux.SO_ERROR, ref code, ref size))
    if code != 0
    {
        fail NetworkError{code: code}
    }
}

func connectTcp(endpoint: SocketEndpoint)->u64 fail
{
    let handle = try open(endpoint, Linux.SOCK_STREAM, Linux.IPPROTO_TCP)
    defer #fail close(handle)

    let address = toAddress(endpoint)
    if Linux.connect(cast(s32, handle), ref address.generic, addressLength(endpoint)) < 0
    {
        let code = Linux.errno()
        if code != Linux.EINTR
        {
            fail NetworkError{code: code}
        }

        try finishInterruptedConnect(cast(s32, handle))
    }

    return handle
}

func listenTcp(endpoint: SocketEndpoint, backlog: s32)->u64 fail
{
    let handle = try open(endpoint, Linux.SOCK_STREAM, Linux.IPPROTO_TCP)
    defer #fail close(handle)
    try bind(handle, endpoint)
    try callSocket(Linux.listen(cast(s32, handle), backlog))
    return handle
}

func bindUdp(endpoint: SocketEndpoint)->u64 fail
{
    let handle = try open(endpoint, Linux.SOCK_DGRAM, Linux.IPPROTO_UDP)
    defer #fail close(handle)
    try bind(handle, endpoint)
    return handle
}

func accept(handle: u64)->u64 fail
{
    return cast(u64, try callSocket(Linux.accept4(cast(s32, handle), null, null, Linux.SOCK_CLOEXEC)))
}

func close(handle: u64)
{
    // Linux retires the descriptor even when close reports EINTR; retrying could close a new owner.
    discard Linux.close(cast(s32, handle))
}

func shutdownWrite(handle: u64) fail
{
    try callSocket(Linux.shutdown(cast(s32, handle), Linux.SHUT_WR))
}

func localAddress(handle: u64)->SocketEndpoint fail
{
    var address: Address
    var size = cast(u32, #sizeof(Address))
    try callSocket(Linux.getsockname(cast(s32, handle), ref address.generic, ref size))
    return try fromAddress(ref address.generic)
}

func receive(handle: u64, buffer: [..] u8)->u64 fail
{
    return cast(u64, try callSocket(Linux.recv(cast(s32, handle), buffer.buffer, buffer.count, 0)))
}

func send(handle: u64, bytes: [..] const u8)->u64 fail
{
    // A closed peer must report an error here instead of raising SIGPIPE in the process.
    return cast(u64, try callSocket(Linux.send(cast(s32, handle), bytes.buffer, bytes.count, Linux.MSG_NOSIGNAL)))
}

func receiveFrom(handle: u64, buffer: [..] u8)->Datagram fail
{
    var address: Address
    var size = cast(u32, #sizeof(Address))

    // MSG_TRUNC returns the length of the datagram, even when it exceeds the buffer.
    let result = try callSocket(Linux.recvfrom(cast(s32, handle), buffer.buffer, buffer.count, Linux.MSG_TRUNC, ref address.generic, ref size))
    let length = cast(u64, result)
    return {endpoint: try fromAddress(ref address.generic),
            count: Math.min(length, buffer.count),
            truncated: length > buffer.count}
}

func sendTo(handle: u64, endpoint: SocketEndpoint, bytes: [..] const u8)->u64 fail
{
    let address = toAddress(endpoint)
    return cast(u64, try callSocket(Linux.sendto(cast(s32, handle), bytes.buffer, bytes.count, 0, ref address.generic, addressLength(endpoint))))
}

private func setOption(handle: u64, level, option: s32, value: *const void, size: u32) fail
{
    try callSocket(Linux.setsockopt(cast(s32, handle), level, option, value, size))
}

private func setFlag(handle: u64, level, option: s32, enabled: bool) fail
{
    let value = enabled ? 1_s32 : 0_s32
    try setOption(handle, level, option, ref value, #sizeof(s32))
}

private func setTimeout(handle: u64, option: s32, timeoutMs: u32) fail
{
    let timeout = Linux.timeval{tv_sec: timeoutMs / 1000, tv_usec: (timeoutMs % 1000) * 1000}
    try setOption(handle, Linux.SOL_SOCKET, option, ref timeout, #sizeof(Linux.timeval))
}

func setNoDelay(handle: u64, enabled: bool) fail       => try setFlag(handle, Linux.IPPROTO_TCP, Linux.TCP_NODELAY, enabled)
func setKeepAlive(handle: u64, enabled: bool) fail     => try setFlag(handle, Linux.SOL_SOCKET, Linux.SO_KEEPALIVE, enabled)
func setBroadcast(handle: u64, enabled: bool) fail     => try setFlag(handle, Linux.SOL_SOCKET, Linux.SO_BROADCAST, enabled)
func setReadTimeout(handle: u64, timeoutMs: u32) fail  => try setTimeout(handle, Linux.SO_RCVTIMEO, timeoutMs)
func setWriteTimeout(handle: u64, timeoutMs: u32) fail => try setTimeout(handle, Linux.SO_SNDTIMEO, timeoutMs)

func setMulticastMembership(handle: u64, group: IpAddress, options: MulticastOptions, join: bool) fail
{
    if group.isIPv4()
    {
        let request = Linux.ip_mreq{imr_multiaddr: toInAddress(group), imr_interface: toInAddress(options.interfaceAddress)}
        let option  = join ? Linux.IP_ADD_MEMBERSHIP : Linux.IP_DROP_MEMBERSHIP
        try setOption(handle, Linux.IPPROTO_IP, option, ref request, #sizeof(Linux.ip_mreq))
    }
    else
    {
        let request = Linux.ipv6_mreq{ipv6mr_multiaddr: {s6_addr: group.bytes}, ipv6mr_interface: options.interfaceIndex}
        let option  = join ? Linux.IPV6_JOIN_GROUP : Linux.IPV6_LEAVE_GROUP
        try setOption(handle, Linux.IPPROTO_IPV6, option, ref request, #sizeof(Linux.ipv6_mreq))
    }
}

// Asks the system resolver for TCP addresses; release the list with [[freeAddresses]].
func resolveAddresses(host: string, service: maybe [*] const u8, filter: AddressFamilyFilter)->maybe *AddressInfo fail
    where result from nothing
{
    var hints: AddressInfo
    hints.ai_socktype = Linux.SOCK_STREAM
    hints.ai_protocol = Linux.IPPROTO_TCP
    switch filter
    {
    case .Any:  hints.ai_family = Linux.AF_UNSPEC
    case .IPv4: hints.ai_family = Linux.AF_INET
    case .IPv6: hints.ai_family = Linux.AF_INET6
    }

    var result: maybe *AddressInfo
    let code = Linux.getaddrinfo(host.buffer, service, ref hints, ref result)
    if code != 0
    {
        fail NetworkError{"host name resolution failed", code: code}
    }

    return result
}

func freeAddresses(addresses: *AddressInfo) => Linux.freeaddrinfo(addresses)
