#global #[Swag.StrictSafety, Swag.NeverLocks]
#global if #os == Swag.TargetOs.Linux
#global export

// The items of a list and what they show stay until `freeaddrinfo` receives the first item.
struct addrinfo
{
    public
    {
        ai_flags:    s32
        ai_family:   s32
        ai_socktype: s32
        ai_protocol: s32
        ai_addrlen:  u32
        #[Swag.View]
        ai_addr: maybe *sockaddr
        #[Swag.View]
        ai_canonname: maybe [*]u8
        #[Swag.View]
        ai_next: maybe *addrinfo
    }
}

const AF_UNSPEC = 0_s32

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func getaddrinfo(node, service: maybe [*] const u8, hints: maybe *const addrinfo, result: *maybe *addrinfo)->s32
    func freeaddrinfo(result: *addrinfo)
}
