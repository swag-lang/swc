#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const AF_PACKET = 17_u16

struct sockaddr
{
    public
    {
        sa_family: u16
        sa_data:   [14] u8
    }
}

#assert(#sizeof(sockaddr) == 16)

const AF_INET      = 2_s32
const AF_INET6     = 10_s32
const SOCK_STREAM  = 1_s32
const SOCK_DGRAM   = 2_s32
const SOCK_CLOEXEC = 0x80000_s32
const MSG_NOSIGNAL = 0x4000_s32
const MSG_TRUNC    = 0x20_s32
const SOL_SOCKET   = 1_s32
const SO_ERROR     = 4_s32
const SO_BROADCAST = 6_s32
const SO_KEEPALIVE = 9_s32
const SO_RCVTIMEO  = 20_s32
const SO_SNDTIMEO  = 21_s32
const SHUT_WR      = 1_s32

struct timeval
{
    public
    {
        tv_sec:  s64
        tv_usec: s64
    }
}

#assert(#sizeof(timeval) == 16)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func socket(domain: s32, kind: s32, protocol: s32)->s32
    func connect(fd: s32, address: *const sockaddr, length: u32)->s32
    func bind(fd: s32, address: *const sockaddr, length: u32)->s32
    func listen(fd: s32, backlog: s32)->s32
    func accept4(fd: s32, address: maybe *sockaddr, length: maybe *u32, flags: s32)->s32
    func getsockname(fd: s32, address: *sockaddr, length: *u32)->s32
    func getsockopt(fd: s32, level: s32, option: s32, value: *void, length: *u32)->s32
    func setsockopt(fd: s32, level: s32, option: s32, value: *const void, length: u32)->s32
    func recv(fd: s32, buffer: *void, size: u64, flags: s32)->s64
    func send(fd: s32, buffer: *const void, size: u64, flags: s32)->s64
    func recvfrom(fd: s32, buffer: *void, size: u64, flags: s32, address: maybe *sockaddr, length: maybe *u32)->s64
    func sendto(fd: s32, buffer: *const void, size: u64, flags: s32, address: *const sockaddr, length: u32)->s64
    func shutdown(fd: s32, how: s32)->s32
}
