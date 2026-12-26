#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const DT_UNKNOWN = 0_u8
const DT_DIR     = 4_u8
const DT_LNK     = 10_u8

struct dirent
{
    public
    {
        d_ino:    u64
        d_off:    s64
        d_reclen: u16
        d_type:   u8
        d_name:   [256] u8
    }
}

#assert(#sizeof(dirent) == 280)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func opendir(name: [*] const u8)->maybe *void
    func closedir(dirp: *void)->s32
    func readdir(dirp: *void)->maybe *dirent
    func rewinddir(dirp: *void)
    func dirfd(dirp: *void)->s32
}
