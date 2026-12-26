#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Copies up to `count` bytes between descriptors. A null `offset` advances the source cursor.
#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func sendfile(outFd, inFd: s32, offset: maybe *s64, count: u64)->s64
