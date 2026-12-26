#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const FIONREAD = 0x541B_u64

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func ioctl(fd: s32, request: u64, args: ...)->s32
