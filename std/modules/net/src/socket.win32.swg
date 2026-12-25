#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace NativeSocket

using Core

/*
Winsock calls behind the portable TCP, UDP and DNS types. Every function reports a failed call as
a [[Net.NetworkError]] carrying the Winsock code; callers check that their socket is open.

Winsock counts its users: each open socket holds one reference, taken before it is created and
given back by [[close]].
*/

const WinsockVersion = 0x0202_u16

alias AddressInfo = Win32.ADDRINFOA

union Address
{
    generic:  Win32.SOCKADDR
    address4: Win32.SOCKADDR_IN
    address6: Win32.SOCKADDR_IN6
}

func toAddress(endpoint: SocketEndpoint)->Address
{
    var result: Address
    if endpoint.address.isIPv4()
    {
        result.address4.sin_family = Win32.AF_INET
        result.address4.sin_port   = Win32.htons(endpoint.port)
        result.address4.sin_addr   = toInAddress(endpoint.address)
    }
    else
    {
        result.address6.sin6_family   = Win32.AF_INET6
        result.address6.sin6_port     = Win32.htons(endpoint.port)
        result.address6.sin6_scope_id = endpoint.address.scopeId
        result.address6.sin6_addr.u6_addr.Byte = endpoint.address.bytes
    }

    return result
}

func fromAddress(address: *const Win32.SOCKADDR)->SocketEndpoint fail
{
    switch address.sa_family
    {
    case Win32.AF_INET:
        let ipv4   = cast(*const Win32.SOCKADDR_IN, cast(*const void, address))
        let octets = cast([*] const u8, cast(*const void, ref ipv4.sin_addr))
        return {address: IpAddress.ipv4([octets[0], octets[1], octets[2], octets[3]]), port: Win32.ntohs(ipv4.sin_port)}

    case Win32.AF_INET6:
        let ipv6 = cast(*const Win32.SOCKADDR_IN6, cast(*const void, address))
        return {address: IpAddress.ipv6(ipv6.sin6_addr.u6_addr.Byte, ipv6.sin6_scope_id), port: Win32.ntohs(ipv6.sin6_port)}

    default:
        fail NetworkError{"socket returned an unsupported address family", code: Win32.WSAEAFNOSUPPORT}
    }
}

private func toInAddress(address: IpAddress)->Win32.IN_ADDR
{
    var result: Win32.IN_ADDR
    result.S_un.S_addr = Win32.htonl(Math.readBigEndian!{u32}(address.bytes.buffer))
    return result
}

private func addressLength(endpoint: SocketEndpoint)->s32
{
    return cast(s32, endpoint.address.isIPv4() ? #sizeof(Win32.SOCKADDR_IN) : #sizeof(Win32.SOCKADDR_IN6))
}

private func checkSocket(result: s32) fail
{
    if result == Win32.SOCKET_ERROR
    {
        fail NetworkError{code: Win32.WSAGetLastError()}
    }
}

private func startup() fail
{
    var data: Win32.WSADATA
    let code = Win32.WSAStartup(WinsockVersion, ref data)
    if code != 0
    {
        fail NetworkError{code: code}
    }

    if data.wVersion != WinsockVersion
    {
        discard Win32.WSACleanup()
        fail NetworkError{code: Win32.WSAVERNOTSUPPORTED}
    }
}

// Checks a new socket, giving back the Winsock reference taken for it when there is none.
private func checkHandle(handle: Win32.SOCKET)->u64 fail
{
    if handle == Win32.INVALID_SOCKET
    {
        let code = Win32.WSAGetLastError()
        discard Win32.WSACleanup()
        fail NetworkError{code: code}
    }

    return handle
}

private func open(endpoint: SocketEndpoint, kind, protocol: s32)->u64 fail
{
    try startup()
    let family = endpoint.address.isIPv4() ? Win32.AF_INET : Win32.AF_INET6
    return try checkHandle(Win32.socket(family, kind, protocol))
}

private func bind(handle: u64, endpoint: SocketEndpoint) fail
{
    let address = toAddress(endpoint)
    try checkSocket(Win32.bind(handle, ref address.generic, addressLength(endpoint)))
}

func connectTcp(endpoint: SocketEndpoint)->u64 fail
{
    let handle = try open(endpoint, Win32.SOCK_STREAM, Win32.IPPROTO_TCP)
    defer #fail close(handle)
    let address = toAddress(endpoint)
    try checkSocket(Win32.connect(handle, ref address.generic, addressLength(endpoint)))
    return handle
}

func listenTcp(endpoint: SocketEndpoint, backlog: s32)->u64 fail
{
    let handle = try open(endpoint, Win32.SOCK_STREAM, Win32.IPPROTO_TCP)
    defer #fail close(handle)
    try bind(handle, endpoint)
    try checkSocket(Win32.listen(handle, backlog))
    return handle
}

func bindUdp(endpoint: SocketEndpoint)->u64 fail
{
    let handle = try open(endpoint, Win32.SOCK_DGRAM, Win32.IPPROTO_UDP)
    defer #fail close(handle)
    try bind(handle, endpoint)
    return handle
}

func accept(handle: u64)->u64 fail
{
    try startup()
    return try checkHandle(Win32.accept(handle, null, null))
}

func close(handle: u64)
{
    discard Win32.closesocket(handle)
    discard Win32.WSACleanup()
}

func shutdownWrite(handle: u64) fail => try checkSocket(Win32.shutdown(handle, Win32.SD_SEND))

func localAddress(handle: u64)->SocketEndpoint fail
{
    var address: Address
    var size = cast(s32, #sizeof(Address))
    try checkSocket(Win32.getsockname(handle, ref address.generic, ref size))
    return try fromAddress(ref address.generic)
}

func receive(handle: u64, buffer: [..] u8)->u64 fail
{
    let count  = cast(s32, Math.min(buffer.count, cast(u64, Swag.S32.Max)))
    let result = Win32.recv(handle, buffer.buffer, count, 0)
    try checkSocket(result)
    return cast(u64, result)
}

func send(handle: u64, bytes: [..] const u8)->u64 fail
{
    let count  = cast(s32, Math.min(bytes.count, cast(u64, Swag.S32.Max)))
    let result = Win32.send(handle, bytes.buffer, count, 0)
    try checkSocket(result)
    return cast(u64, result)
}

func receiveFrom(handle: u64, buffer: [..] u8)->Datagram fail
{
    var address: Address
    var size     = cast(s32, #sizeof(Address))
    let capacity = Math.min(buffer.count, cast(u64, Swag.S32.Max))
    let result   = Win32.recvfrom(handle, buffer.buffer, cast(s32, capacity), 0, ref address.generic, ref size)

    // Winsock fills the buffer, then reports a datagram that does not fit as an error.
    let truncated = result == Win32.SOCKET_ERROR and Win32.WSAGetLastError() == Win32.WSAEMSGSIZE
    if not truncated
    {
        try checkSocket(result)
    }

    return {endpoint: try fromAddress(ref address.generic),
            count: truncated ? capacity : cast(u64, result),
            truncated: truncated}
}

func sendTo(handle: u64, endpoint: SocketEndpoint, bytes: [..] const u8)->u64 fail
{
    if bytes.count > cast(u64, Swag.S32.Max)
    {
        fail Errors.BadParameterError{}
    }

    let address = toAddress(endpoint)
    let result  = Win32.sendto(handle, bytes.buffer, cast(s32, bytes.count), 0, ref address.generic, addressLength(endpoint))
    try checkSocket(result)
    return cast(u64, result)
}

private func setOption(handle: u64, level, option: s32, value: *const void, size: s32) fail
{
    try checkSocket(Win32.setsockopt(handle, level, option, cast(*const u8, value), size))
}

private func setFlag(handle: u64, level, option: s32, enabled: bool) fail
{
    let value = enabled ? 1_s32 : 0_s32
    try setOption(handle, level, option, ref value, #sizeof(s32))
}

private func setTimeout(handle: u64, option: s32, timeoutMs: u32) fail
{
    try setOption(handle, Win32.SOL_SOCKET, option, ref timeoutMs, #sizeof(u32))
}

func setNoDelay(handle: u64, enabled: bool) fail       => try setFlag(handle, Win32.IPPROTO_TCP, Win32.TCP_NODELAY, enabled)
func setKeepAlive(handle: u64, enabled: bool) fail     => try setFlag(handle, Win32.SOL_SOCKET, Win32.SO_KEEPALIVE, enabled)
func setBroadcast(handle: u64, enabled: bool) fail     => try setFlag(handle, Win32.SOL_SOCKET, Win32.SO_BROADCAST, enabled)
func setReadTimeout(handle: u64, timeoutMs: u32) fail  => try setTimeout(handle, Win32.SO_RCVTIMEO, timeoutMs)
func setWriteTimeout(handle: u64, timeoutMs: u32) fail => try setTimeout(handle, Win32.SO_SNDTIMEO, timeoutMs)

func setMulticastMembership(handle: u64, group: IpAddress, options: MulticastOptions, join: bool) fail
{
    if group.isIPv4()
    {
        let request = Win32.IP_MREQ{imr_multiaddr: toInAddress(group), imr_interface: toInAddress(options.interfaceAddress)}
        let option  = join ? Win32.IP_ADD_MEMBERSHIP : Win32.IP_DROP_MEMBERSHIP
        try setOption(handle, Win32.IPPROTO_IP, option, ref request, #sizeof(Win32.IP_MREQ))
    }
    else
    {
        var request: Win32.IPV6_MREQ
        request.ipv6mr_multiaddr.u6_addr.Byte = group.bytes
        request.ipv6mr_interface = options.interfaceIndex
        let option = join ? Win32.IPV6_JOIN_GROUP : Win32.IPV6_LEAVE_GROUP
        try setOption(handle, Win32.IPPROTO_IPV6, option, ref request, #sizeof(Win32.IPV6_MREQ))
    }
}

// Asks the system resolver for TCP addresses; release the list with [[freeAddresses]].
func resolveAddresses(host: string, service: maybe [*] const u8, filter: AddressFamilyFilter)->maybe *AddressInfo fail
    where result from nothing
{
    try startup()
    defer #fail discard Win32.WSACleanup()

    var hints: AddressInfo
    hints.ai_socktype = Win32.SOCK_STREAM
    hints.ai_protocol = Win32.IPPROTO_TCP
    switch filter
    {
    case .Any:  hints.ai_family = Win32.AF_UNSPEC
    case .IPv4: hints.ai_family = Win32.AF_INET
    case .IPv6: hints.ai_family = Win32.AF_INET6
    }

    var result: maybe *AddressInfo
    let code = Win32.getaddrinfo(host.buffer, service, ref hints, ref result)
    if code != 0
    {
        fail NetworkError{"host name resolution failed", code: code}
    }

    return result
}

func freeAddresses(addresses: *AddressInfo)
{
    Win32.freeaddrinfo(addresses)
    discard Win32.WSACleanup()
}
