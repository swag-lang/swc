#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const EFD_SEMAPHORE = 0x1_s32
const EFD_NONBLOCK  = O_NONBLOCK
const EFD_CLOEXEC   = O_CLOEXEC

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func eventfd(initval: u32, flags: s32)->s32
