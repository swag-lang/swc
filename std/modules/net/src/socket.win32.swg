#global #[Swag.StrictSafety, Swag.NeverLocks]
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

// Winsock reads and writes one of these with its length, and 'generic' gives the family that says which.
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
        result.address4.sin_port   = Math.nativeToBigEndian(endpoint.port)
        result.address4.sin_addr   = toInAddress(endpoint.address)
    }
    else
    {
        result.address6.sin6_family   = Win32.AF_INET6
        result.address6.sin6_port     = Math.nativeToBigEndian(endpoint.port)
        result.address6.sin6_scope_id = endpoint.address.scopeId
        result.address6.sin6_addr.u6_addr.Byte = endpoint.address.bytes
    }

    return result
}

func fromAddress(address: Address)->SocketEndpoint fail
{
    switch address.generic.sa_family
    {
    case Win32.AF_INET:
        var octets: [4] u8
        Slice.storeAt(octets, 0, address.address4.sin_addr.S_un.S_addr)
        return {address: IpAddress.ipv4(octets), port: Math.bigEndianToNative(address.address4.sin_port)}

    case Win32.AF_INET6:
        let ipv6 = address.address6
        return {address: IpAddress.ipv6(ipv6.sin6_addr.u6_addr.Byte, ipv6.sin6_scope_id), port: Math.bigEndianToNative(ipv6.sin6_port)}

    default:
        fail NetworkError{"socket returned an unsupported address family", code: Win32.WSAEAFNOSUPPORT}
    }
}

// The octets are already in the order of the network.
private func toInAddress(address: IpAddress)->Win32.IN_ADDR
{
    var result: Win32.IN_ADDR
    result.S_un.S_addr = Slice.loadAt!{u32}(address.bytes)
    return result
}

private func addressLength(endpoint: SocketEndpoint)->s32
{
    return cast(s32, endpoint.address.isIPv4() ? #sizeof(Win32.SOCKADDR_IN) : #sizeof(Win32.SOCKADDR_IN6))
}

/*
The calls of Winsock, whose arguments say how many bytes it can read or write. Those that receive numbers only are together.
*/

private enum Call
{
    Listen
    ShutdownSend
    Close
    Cleanup
    LastError
}

// Runs a call that receives a socket and at most one number.
private func callNative(call: Call, handle: u64 = 0, value: s32 = 0)->s32
{
    #[Swag.Trusted("Winsock receives numbers, and no address")]
    {
        switch call
        {
        case .Listen:       return Win32.listen(handle, value)
        case .ShutdownSend: return Win32.shutdown(handle, Win32.SD_SEND)
        case .Close:        return Win32.closesocket(handle)
        case .Cleanup:      return Win32.WSACleanup()
        case .LastError:    return Win32.WSAGetLastError()
        }
    }
}

private func startNative(data: *Win32.WSADATA)->s32
{
    #[Swag.Trusted("Winsock writes one WSADATA, which is there")]
    {
        return Win32.WSAStartup(WinsockVersion, data)
    }
}

private func openNative(family, kind, protocol: s32)->Win32.SOCKET
{
    #[Swag.Trusted("Winsock receives three numbers")]
    {
        return Win32.socket(family, kind, protocol)
    }
}

private func acceptNative(handle: u64)->Win32.SOCKET
{
    #[Swag.Trusted("Winsock receives a number, and gives no address back")]
    {
        return Win32.accept(handle, null, null)
    }
}

private func bindNative(handle: u64, endpoint: SocketEndpoint)->s32
{
    let address = toAddress(endpoint)
    #[Swag.Trusted("The length is the one of the address of this family, which the union holds")]
    {
        return Win32.bind(handle, ref address.generic, addressLength(endpoint))
    }
}

private func connectNative(handle: u64, endpoint: SocketEndpoint)->s32
{
    let address = toAddress(endpoint)
    #[Swag.Trusted("The length is the one of the address of this family, which the union holds")]
    {
        return Win32.connect(handle, ref address.generic, addressLength(endpoint))
    }
}

private func localAddressNative(handle: u64, address: *Address)->s32
{
    var size = cast(s32, #sizeof(Address))
    #[Swag.Trusted("Winsock writes at most 'size' bytes, which is the size of the union")]
    {
        return Win32.getsockname(handle, ref address.generic, ref size)
    }
}

// Limits a slice to the byte counts that Winsock takes.
private func nativeCount(bytes: [..] const u8)->s32 => cast(s32, Math.min(bytes.count, cast(u64, Swag.S32.Max)))

private func receiveNative(handle: u64, buffer: [..] u8)->s32
{
    #[Swag.Trusted("Winsock writes at most the bytes of the slice")]
    {
        return Win32.recv(handle, buffer.buffer, nativeCount(buffer), 0)
    }
}

private func sendNative(handle: u64, bytes: [..] const u8)->s32
{
    #[Swag.Trusted("Winsock reads at most the bytes of the slice")]
    {
        return Win32.send(handle, bytes.buffer, nativeCount(bytes), 0)
    }
}

private func receiveFromNative(handle: u64, buffer: [..] u8, address: *Address)->s32
{
    var size = cast(s32, #sizeof(Address))
    #[Swag.Trusted("Winsock writes at most the bytes of the slice, and 'size' bytes in the union, which is its size")]
    {
        return Win32.recvfrom(handle, buffer.buffer, nativeCount(buffer), 0, ref address.generic, ref size)
    }
}

private func sendToNative(handle: u64, endpoint: SocketEndpoint, bytes: [..] const u8)->s32
{
    let address = toAddress(endpoint)
    #[Swag.Trusted("Winsock reads at most the bytes of the slice, and the address of this family, which the union holds")]
    {
        return Win32.sendto(handle, bytes.buffer, nativeCount(bytes), 0, ref address.generic, addressLength(endpoint))
    }
}

private func setOptionNative!{T}(handle: u64, level, option: s32, value: *const T)->s32
{
    #[Swag.Trusted("Winsock reads the bytes of this value, and keeps no address")]
    {
        return Win32.setsockopt(handle, level, option, cast(*const u8, cast(*const void, value)), #sizeof(T))
    }
}

private func checkSocket(result: s32) fail
{
    if result == Win32.SOCKET_ERROR
    {
        fail NetworkError{code: callNative(.LastError)}
    }
}

private func startup() fail
{
    var data: Win32.WSADATA
    let code = startNative(ref data)
    if code != 0
    {
        fail NetworkError{code: code}
    }

    if data.wVersion != WinsockVersion
    {
        discard callNative(.Cleanup)
        fail NetworkError{code: Win32.WSAVERNOTSUPPORTED}
    }
}

// Checks a new socket, giving back the Winsock reference taken for it when there is none.
private func checkHandle(handle: Win32.SOCKET)->u64 fail
{
    if handle == Win32.INVALID_SOCKET
    {
        let code = callNative(.LastError)
        discard callNative(.Cleanup)
        fail NetworkError{code: code}
    }

    return handle
}

private func open(endpoint: SocketEndpoint, kind, protocol: s32)->u64 fail
{
    try startup()
    let family = endpoint.address.isIPv4() ? Win32.AF_INET : Win32.AF_INET6
    return try checkHandle(openNative(family, kind, protocol))
}

private func bind(handle: u64, endpoint: SocketEndpoint) fail
{
    try checkSocket(bindNative(handle, endpoint))
}

func connectTcp(endpoint: SocketEndpoint)->u64 fail
{
    let handle = try open(endpoint, Win32.SOCK_STREAM, Win32.IPPROTO_TCP)
    defer #fail close(handle)
    try checkSocket(connectNative(handle, endpoint))
    return handle
}

func listenTcp(endpoint: SocketEndpoint, backlog: s32)->u64 fail
{
    let handle = try open(endpoint, Win32.SOCK_STREAM, Win32.IPPROTO_TCP)
    defer #fail close(handle)
    try bind(handle, endpoint)
    try checkSocket(callNative(.Listen, handle, backlog))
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
    return try checkHandle(acceptNative(handle))
}

func close(handle: u64)
{
    discard callNative(.Close, handle)
    discard callNative(.Cleanup)
}

func shutdownWrite(handle: u64) fail => try checkSocket(callNative(.ShutdownSend, handle))

func localAddress(handle: u64)->SocketEndpoint fail
{
    var address: Address
    try checkSocket(localAddressNative(handle, ref address))
    return try fromAddress(address)
}

func receive(handle: u64, buffer: [..] u8)->u64 fail
{
    let result = receiveNative(handle, buffer)
    try checkSocket(result)
    return cast(u64, result)
}

func send(handle: u64, bytes: [..] const u8)->u64 fail
{
    let result = sendNative(handle, bytes)
    try checkSocket(result)
    return cast(u64, result)
}

func receiveFrom(handle: u64, buffer: [..] u8)->Datagram fail
{
    var address: Address
    let result = receiveFromNative(handle, buffer, ref address)

    // Winsock fills the buffer, then reports a datagram that does not fit as an error.
    let truncated = result == Win32.SOCKET_ERROR and callNative(.LastError) == Win32.WSAEMSGSIZE
    if not truncated
    {
        try checkSocket(result)
    }

    return {endpoint: try fromAddress(address),
            count: cast(u64, truncated ? nativeCount(buffer) : result),
            truncated: truncated}
}

func sendTo(handle: u64, endpoint: SocketEndpoint, bytes: [..] const u8)->u64 fail
{
    if bytes.count > cast(u64, Swag.S32.Max)
    {
        fail Errors.BadParameterError{}
    }

    let result = sendToNative(handle, endpoint, bytes)
    try checkSocket(result)
    return cast(u64, result)
}

private func setOption!{T}(handle: u64, level, option: s32, value: T) fail
{
    try checkSocket(setOptionNative(handle, level, option, ref value))
}

private func setFlag(handle: u64, level, option: s32, enabled: bool) fail
{
    let value = enabled ? 1_s32 : 0_s32
    try setOption(handle, level, option, value)
}

private func setTimeout(handle: u64, option: s32, timeoutMs: u32) fail
{
    try setOption(handle, Win32.SOL_SOCKET, option, timeoutMs)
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
        try setOption(handle, Win32.IPPROTO_IP, option, request)
    }
    else
    {
        var request: Win32.IPV6_MREQ
        request.ipv6mr_multiaddr.u6_addr.Byte = group.bytes
        request.ipv6mr_interface = options.interfaceIndex
        let option = join ? Win32.IPV6_JOIN_GROUP : Win32.IPV6_LEAVE_GROUP
        try setOption(handle, Win32.IPPROTO_IPV6, option, request)
    }
}

// Owns the list of addresses that the system resolver allocated.
#[Swag.NoCopy]
struct AddressList
{
    #[Swag.Owns]
    first: maybe *AddressInfo
}

impl AddressList
{
    mtd opDrop()
    {
        if .first
        {
            #[Swag.Trusted("The resolver made this list, and it goes back once")]
            {
                Win32.freeaddrinfo(.first)
                discard Win32.WSACleanup()
            }

            .first = null
        }
    }
}

// Returns the address of one item of an [[AddressList]].
func addressOf(info: *const AddressInfo)->Address
{
    var result: Address
    if info.ai_addr
    {
        #[Swag.Trusted("The resolver gives 'ai_addrlen' bytes there, and no more than the union has are copied")]
        {
            Memory.copy(ref result, info.ai_addr, Math.min(cast(u64, info.ai_addrlen), #sizeof(Address)))
        }
    }

    return result
}

private func resolveNative(host: *const String, service: maybe *const String, hints: *const AddressInfo, result: *AddressList)->s32
{
    #[Swag.Trusted("The two texts end with a zero, and the resolver gives the address of a list that is ours")]
    {
        return Win32.getaddrinfo(host.storage(), service ? service.storage() : null, hints, ref result.first)
    }
}

// Asks the system resolver for TCP addresses.
func resolveAddresses(host: *const String, service: maybe *const String, filter: AddressFamilyFilter)->AddressList fail
    where result from nothing
{
    try startup()
    defer #fail discard callNative(.Cleanup)

    var hints: AddressInfo
    #[Swag.Trusted("The request only holds these numbers: it gives no address and no size to the resolver")]
    {
        hints.ai_socktype = Win32.SOCK_STREAM
        hints.ai_protocol = Win32.IPPROTO_TCP
        switch filter
        {
        case .Any:  hints.ai_family = Win32.AF_UNSPEC
        case .IPv4: hints.ai_family = Win32.AF_INET
        case .IPv6: hints.ai_family = Win32.AF_INET6
        }
    }

    var result: #returntype
    let code = resolveNative(host, service, ref hints, ref result)
    if code != 0
    {
        fail NetworkError{"host name resolution failed", code: code}
    }

    return result
}
