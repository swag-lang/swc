#global #[Swag.StrictSafety, Swag.NeverLocks]
#global if #os == Swag.TargetOs.Linux
#global export

// The texts are in the buffer that `getpwuid_r` received.
struct passwd
{
    public
    {
        #[Swag.View]
        pw_name: maybe [*] u8
        #[Swag.View]
        pw_passwd: maybe [*] u8
        pw_uid:    u32
        pw_gid:    u32
        #[Swag.View]
        pw_gecos: maybe [*] u8
        #[Swag.View]
        pw_dir: maybe [*] u8
        #[Swag.View]
        pw_shell: maybe [*] u8
    }
}

#assert(#sizeof(passwd) == 48)
#assert(#offsetof(passwd.pw_dir) == 32)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func getpwuid_r(uid: u32, pwd: *passwd, buf: [*] u8, buflen: u64, result: *maybe *passwd)->s32
