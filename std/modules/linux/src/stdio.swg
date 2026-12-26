#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func renameat(olddirfd: s32, oldpath: [*] const u8, newdirfd: s32, newpath: [*] const u8)->s32

const RENAME_NOREPLACE = 1_u32

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func renameat2(olddirfd: s32, oldpath: [*] const u8, newdirfd: s32, newpath: [*] const u8, flags: u32)->s32
