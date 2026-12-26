#global #[Swag.StrictSafety, Swag.NeverLocks]
#global if #os == Swag.TargetOs.Linux
#global export

// The list is one block of the system: all its addresses stay until `freeifaddrs` receives the first item.
struct ifaddrs
{
    public
    {
        #[Swag.View]
        ifa_next: maybe *ifaddrs
        #[Swag.View]
        ifa_name:  maybe [*] u8
        ifa_flags: u32
        #[Swag.View]
        ifa_addr: maybe *sockaddr
        #[Swag.View]
        ifa_netmask: maybe *sockaddr
        ifa_ifu:     union
        {
            ifu_broadaddr: maybe *sockaddr
            ifu_dstaddr:   maybe *sockaddr
        }
        ifa_data: maybe *void
    }
}

#assert(#sizeof(ifaddrs) == 56)
#assert(#offsetof(ifaddrs.ifa_addr) == 24)
#assert(#offsetof(ifaddrs.ifa_data) == 48)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func getifaddrs(ifap: *maybe *ifaddrs)->s32
    func freeifaddrs(ifa: *ifaddrs)
}
