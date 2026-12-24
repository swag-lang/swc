#global if #os == Swag.TargetOs.Linux
#global export

struct addrinfo
{
    public
    {
        ai_flags:     s32
        ai_family:    s32
        ai_socktype:  s32
        ai_protocol:  s32
        ai_addrlen:   u32
        ai_addr:      maybe *sockaddr
        ai_canonname: maybe [*]u8
        ai_next:      maybe *addrinfo
    }
}

const AF_UNSPEC = 0_s32

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func getaddrinfo(node, service: maybe [*] const u8, hints: maybe *const addrinfo, result: *maybe *addrinfo)->s32
    func freeaddrinfo(result: *addrinfo)
}
