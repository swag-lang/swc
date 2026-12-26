#global #[Swag.StrictSafety, Swag.NeverLocks]
#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace NativeSocket

using Core

/*
Berkeley socket calls behind the portable TCP, UDP and DNS types. Every function reports a failed
call as a [[Net.NetworkError]] carrying `errno`; callers check that their socket is open.
*/

alias AddressInfo = Linux.addrinfo

// The kernel reads and writes one of these with its length, and 'generic' gives the family that says which.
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
        result.address4.sin_port   = Math.nativeToBigEndian(endpoint.port)
        result.address4.sin_addr   = toInAddress(endpoint.address)
    }
    else
    {
        result.address6.sin6_family       = cast(u16, Linux.AF_INET6)
        result.address6.sin6_port         = Math.nativeToBigEndian(endpoint.port)
        result.address6.sin6_scope_id     = endpoint.address.scopeId
        result.address6.sin6_addr.s6_addr = endpoint.address.bytes
    }

    return result
}

func fromAddress(address: Address)->SocketEndpoint fail
{
    switch cast(s32, address.generic.sa_family)
    {
    case Linux.AF_INET:
        var octets: [4] u8
        Slice.storeAt(octets, 0, address.address4.sin_addr.s_addr)
        return {address: IpAddress.ipv4(octets), port: Math.bigEndianToNative(address.address4.sin_port)}

    case Linux.AF_INET6:
        let ipv6 = address.address6
        return {address: IpAddress.ipv6(ipv6.sin6_addr.s6_addr, ipv6.sin6_scope_id), port: Math.bigEndianToNative(ipv6.sin6_port)}

    default:
        fail NetworkError{"socket returned an unsupported address family", code: Linux.EAFNOSUPPORT}
    }
}

// The octets are already in the order of the network.
private func toInAddress(address: IpAddress)->Linux.in_addr
{
    return {s_addr: Slice.loadAt!{u32}(address.bytes)}
}

private func addressLength(endpoint: SocketEndpoint)->u32
{
    return cast(u32, endpoint.address.isIPv4() ? #sizeof(Linux.sockaddr_in) : #sizeof(Linux.sockaddr_in6))
}

/*
The calls of the system, whose arguments say how many bytes it can read or write. Those that receive numbers only are together.
*/

private enum Call
{
    Listen
    Accept
    ShutdownWrite
    Close
}

private func openNative(family, kind, protocol: s32)->s32
{
    #[Swag.Trusted("The system receives three numbers")]
    {
        return Linux.socket(family, kind | Linux.SOCK_CLOEXEC, protocol)
    }
}

// Runs a call that receives a socket and at most one number.
private func callNative(call: Call, handle: u64, value: s32 = 0)->s32
{
    let socket = cast(s32, handle)
    #[Swag.Trusted("The system receives numbers, and no address")]
    {
        switch call
        {
        case .Listen:        return Linux.listen(socket, value)
        case .Accept:        return Linux.accept4(socket, null, null, Linux.SOCK_CLOEXEC)
        case .ShutdownWrite: return Linux.shutdown(socket, Linux.SHUT_WR)
        case .Close:         return Linux.close(socket)
        }
    }
}

private func bindNative(handle: u64, endpoint: SocketEndpoint)->s32
{
    let address = toAddress(endpoint)
    #[Swag.Trusted("The length is the one of the address of this family, which the union holds")]
    {
        return Linux.bind(cast(s32, handle), ref address.generic, addressLength(endpoint))
    }
}

private func connectNative(handle: u64, endpoint: SocketEndpoint)->s32
{
    let address = toAddress(endpoint)
    #[Swag.Trusted("The length is the one of the address of this family, which the union holds")]
    {
        return Linux.connect(cast(s32, handle), ref address.generic, addressLength(endpoint))
    }
}

private func pollNative(descriptor: *Linux.pollfd)->s32
{
    #[Swag.Trusted("The system reads and writes one descriptor, which is there")]
    {
        return Linux.poll(descriptor, 1, -1)
    }
}

// Reads the error that a socket keeps in `code`.
private func pendingErrorNative(handle: u64, code: *s32)->s32
{
    var size = cast(u32, #sizeof(s32))
    #[Swag.Trusted("The system writes at most 'size' bytes, which is the size of the number")]
    {
        return Linux.getsockopt(cast(s32, handle), Linux.SOL_SOCKET, Linux.SO_ERROR, code, ref size)
    }
}

private func localAddressNative(handle: u64, address: *Address)->s32
{
    var size = cast(u32, #sizeof(Address))
    #[Swag.Trusted("The system writes at most 'size' bytes, which is the size of the union")]
    {
        return Linux.getsockname(cast(s32, handle), ref address.generic, ref size)
    }
}

private func receiveNative(handle: u64, buffer: [..] u8)->s64
{
    #[Swag.Trusted("The system writes at most the bytes of the slice")]
    {
        return Linux.recv(cast(s32, handle), buffer.buffer, buffer.count, 0)
    }
}

private func sendNative(handle: u64, bytes: [..] const u8)->s64
{
    // A closed peer must report an error here instead of raising SIGPIPE in the process.
    #[Swag.Trusted("The system reads the bytes of the slice")]
    {
        return Linux.send(cast(s32, handle), bytes.buffer, bytes.count, Linux.MSG_NOSIGNAL)
    }
}

private func receiveFromNative(handle: u64, buffer: [..] u8, address: *Address)->s64
{
    var size = cast(u32, #sizeof(Address))

    // MSG_TRUNC returns the length of the datagram, even when it exceeds the buffer.
    #[Swag.Trusted("The system writes at most the bytes of the slice, and 'size' bytes in the union, which is its size")]
    {
        return Linux.recvfrom(cast(s32, handle), buffer.buffer, buffer.count, Linux.MSG_TRUNC, ref address.generic, ref size)
    }
}

private func sendToNative(handle: u64, endpoint: SocketEndpoint, bytes: [..] const u8)->s64
{
    let address = toAddress(endpoint)
    #[Swag.Trusted("The system reads the bytes of the slice, and the address of this family, which the union holds")]
    {
        return Linux.sendto(cast(s32, handle), bytes.buffer, bytes.count, 0, ref address.generic, addressLength(endpoint))
    }
}

private func setOptionNative!{T}(handle: u64, level, option: s32, value: *const T)->s32
{
    #[Swag.Trusted("The system reads the bytes of this value, and keeps no address")]
    {
        return Linux.setsockopt(cast(s32, handle), level, option, value, #sizeof(T))
    }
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
    return cast(u64, try callSocket(openNative(family, kind, protocol)))
}

private func bind(handle: u64, endpoint: SocketEndpoint) fail
{
    try callSocket(bindNative(handle, endpoint))
}

// An interrupted `connect` continues in the background: wait for it instead of repeating the call.
private func finishInterruptedConnect(handle: u64) fail
{
    var descriptor = Linux.pollfd{fd: cast(s32, handle), events: Linux.POLLOUT}
    try callSocket(pollNative(ref descriptor))

    var code: s32
    try callSocket(pendingErrorNative(handle, ref code))
    if code != 0
    {
        fail NetworkError{code: code}
    }
}

func connectTcp(endpoint: SocketEndpoint)->u64 fail
{
    let handle = try open(endpoint, Linux.SOCK_STREAM, Linux.IPPROTO_TCP)
    defer #fail close(handle)
    if connectNative(handle, endpoint) < 0
    {
        let code = Linux.errno()
        if code != Linux.EINTR
        {
            fail NetworkError{code: code}
        }

        try finishInterruptedConnect(handle)
    }

    return handle
}

func listenTcp(endpoint: SocketEndpoint, backlog: s32)->u64 fail
{
    let handle = try open(endpoint, Linux.SOCK_STREAM, Linux.IPPROTO_TCP)
    defer #fail close(handle)
    try bind(handle, endpoint)
    try callSocket(callNative(.Listen, handle, backlog))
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
    return cast(u64, try callSocket(callNative(.Accept, handle)))
}

func close(handle: u64)
{
    // Linux retires the descriptor even when close reports EINTR; retrying could close a new owner.
    discard callNative(.Close, handle)
}

func shutdownWrite(handle: u64) fail
{
    try callSocket(callNative(.ShutdownWrite, handle))
}

func localAddress(handle: u64)->SocketEndpoint fail
{
    var address: Address
    try callSocket(localAddressNative(handle, ref address))
    return try fromAddress(address)
}

func receive(handle: u64, buffer: [..] u8)->u64 fail
{
    return cast(u64, try callSocket(receiveNative(handle, buffer)))
}

func send(handle: u64, bytes: [..] const u8)->u64 fail
{
    return cast(u64, try callSocket(sendNative(handle, bytes)))
}

func receiveFrom(handle: u64, buffer: [..] u8)->Datagram fail
{
    var address: Address
    let length = cast(u64, try callSocket(receiveFromNative(handle, buffer, ref address)))
    return {endpoint: try fromAddress(address),
            count: Math.min(length, buffer.count),
            truncated: length > buffer.count}
}

func sendTo(handle: u64, endpoint: SocketEndpoint, bytes: [..] const u8)->u64 fail
{
    return cast(u64, try callSocket(sendToNative(handle, endpoint, bytes)))
}

private func setOption!{T}(handle: u64, level, option: s32, value: T) fail
{
    try callSocket(setOptionNative(handle, level, option, ref value))
}

private func setFlag(handle: u64, level, option: s32, enabled: bool) fail
{
    let value = enabled ? 1_s32 : 0_s32
    try setOption(handle, level, option, value)
}

private func setTimeout(handle: u64, option: s32, timeoutMs: u32) fail
{
    let timeout = Linux.timeval{tv_sec: timeoutMs / 1000, tv_usec: (timeoutMs % 1000) * 1000}
    try setOption(handle, Linux.SOL_SOCKET, option, timeout)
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
        try setOption(handle, Linux.IPPROTO_IP, option, request)
    }
    else
    {
        let request = Linux.ipv6_mreq{ipv6mr_multiaddr: {s6_addr: group.bytes}, ipv6mr_interface: options.interfaceIndex}
        let option  = join ? Linux.IPV6_JOIN_GROUP : Linux.IPV6_LEAVE_GROUP
        try setOption(handle, Linux.IPPROTO_IPV6, option, request)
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
                Linux.freeaddrinfo(.first)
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
        return Linux.getaddrinfo(host.storage(), service ? service.storage() : null, hints, ref result.first)
    }
}

// Asks the system resolver for TCP addresses.
func resolveAddresses(host: *const String, service: maybe *const String, filter: AddressFamilyFilter)->AddressList fail
    where result from nothing
{
    var hints: AddressInfo
    #[Swag.Trusted("The request only holds these numbers: it gives no address and no size to the resolver")]
    {
        hints.ai_socktype = Linux.SOCK_STREAM
        hints.ai_protocol = Linux.IPPROTO_TCP
        switch filter
        {
        case .Any:  hints.ai_family = Linux.AF_UNSPEC
        case .IPv4: hints.ai_family = Linux.AF_INET
        case .IPv6: hints.ai_family = Linux.AF_INET6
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
