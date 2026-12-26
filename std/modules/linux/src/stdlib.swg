#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func realpath(path: [*] const u8, resolved_path: maybe [*] u8)->maybe [*] u8
    func calloc(nmemb: u64, size: u64)->maybe *void
    func free(ptr: maybe *void)
    func mkdtemp(template: [*] u8)->maybe [*] u8
    func getenv(name: [*] const u8)->maybe [*] u8
    func setenv(name: [*] const u8, value: [*] const u8, overwrite: s32)->s32
    func unsetenv(name: [*] const u8)->s32
    #[Swag.NoReturn]
    func exit(status: s32)
}
