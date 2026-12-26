#global #[Swag.StrictSafety, Swag.NeverLocks]
#global if #os == Swag.TargetOs.Linux
#global export

// High-level libfuse 3 ABI, from the upstream 3.17.2 headers.
//
// The optional library is loaded by its owner; these aliases do not acquire a mount.
// File-info members used by the adapter belong to the stable libfuse 3 prefix.
struct fuse_args
{
    public
    {
        argc: s32
        #[Swag.View]
        argv:      maybe [*]maybe *u8
        allocated: s32
    }
}

struct fuse_file_info
{
    public
    {
        flags:        s32
        flags_bits:   u32
        padding2:     u32
        padding3:     u32
        fh:           u64
        lock_owner:   u64
        poll_events:  u32
        backing_id:   s32
        compat_flags: u64
        reserved:     [2]u64
    }
}

struct fuse_context
{
    public
    {
        fuse:         maybe *void
        uid:          u32
        gid:          u32
        pid:          s32
        private_data: maybe *void
        umask:        u32
    }
}

#[Swag.CallingConvention(.C)]
alias fuse_getattr_fn       = func([*] const u8, *stat, maybe *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_path_fn          = func([*] const u8)->s32

#[Swag.CallingConvention(.C)]
alias fuse_mkdir_fn         = func([*] const u8, u32)->s32

#[Swag.CallingConvention(.C)]
alias fuse_rename_fn        = func([*] const u8, [*] const u8, u32)->s32

#[Swag.CallingConvention(.C)]
alias fuse_chmod_fn         = func(maybe [*] const u8, u32, maybe *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_chown_fn         = func(maybe [*] const u8, u32, u32, maybe *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_truncate_fn      = func(maybe [*] const u8, s64, maybe *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_open_fn          = func([*] const u8, *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_read_fn          = func(maybe [*] const u8, [*]u8, u64, s64, *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_write_fn         = func(maybe [*] const u8, [*] const u8, u64, s64, *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_statfs_fn        = func([*] const u8, *statvfs)->s32

#[Swag.CallingConvention(.C)]
alias fuse_flush_fn         = func(maybe [*] const u8, *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_fsync_fn         = func(maybe [*] const u8, s32, *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_fill_dir_fn      = func(*void, [*] const u8, maybe *const stat, s64, s32)->s32

#[Swag.CallingConvention(.C)]
alias fuse_readdir_fn       = func([*] const u8, *void, fuse_fill_dir_fn, s64, *fuse_file_info, s32)->s32

#[Swag.CallingConvention(.C)]
alias fuse_access_fn        = func([*] const u8, s32)->s32

#[Swag.CallingConvention(.C)]
alias fuse_create_fn        = func([*] const u8, u32, *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_utimens_fn       = func(maybe [*] const u8, maybe [*] const timespec, maybe *fuse_file_info)->s32

#[Swag.CallingConvention(.C)]
alias fuse_new_fn           = func(*fuse_args, *const fuse_operations, u64, maybe *void)->maybe *void

#[Swag.CallingConvention(.C)]
alias fuse_mount_fn         = func(*void, [*] const u8)->s32

#[Swag.CallingConvention(.C)]
alias fuse_void_fn          = func(*void)

#[Swag.CallingConvention(.C)]
alias fuse_loop_fn          = func(*void)->s32

#[Swag.CallingConvention(.C)]
alias fuse_get_context_fn   = func()->*fuse_context

#[Swag.CallingConvention(.C)]
alias fuse_opt_free_args_fn = func(*fuse_args)

#[Swag.CallingConvention(.C)]
alias fuse_init_fn          = func(*void, *void)->maybe *void

struct fuse_operations
{
    public
    {
        getattr:         maybe fuse_getattr_fn
        readlink:        maybe *void
        mknod:           maybe *void
        mkdir:           maybe fuse_mkdir_fn
        unlink:          maybe fuse_path_fn
        rmdir:           maybe fuse_path_fn
        symlink:         maybe *void
        rename:          maybe fuse_rename_fn
        link:            maybe *void
        chmod:           maybe fuse_chmod_fn
        chown:           maybe fuse_chown_fn
        truncate:        maybe fuse_truncate_fn
        open:            maybe fuse_open_fn
        read:            maybe fuse_read_fn
        write:           maybe fuse_write_fn
        statfs:          maybe fuse_statfs_fn
        flush:           maybe fuse_flush_fn
        release:         maybe fuse_flush_fn
        fsync:           maybe fuse_fsync_fn
        setxattr:        maybe *void
        getxattr:        maybe *void
        listxattr:       maybe *void
        removexattr:     maybe *void
        opendir:         maybe fuse_open_fn
        readdir:         maybe fuse_readdir_fn
        releasedir:      maybe fuse_flush_fn
        fsyncdir:        maybe fuse_fsync_fn
        init:            maybe fuse_init_fn
        destroy:         maybe *void
        access:          maybe fuse_access_fn
        create:          maybe fuse_create_fn
        lock:            maybe *void
        utimens:         maybe fuse_utimens_fn
        bmap:            maybe *void
        ioctl:           maybe *void
        poll:            maybe *void
        write_buf:       maybe *void
        read_buf:        maybe *void
        flock:           maybe *void
        fallocate:       maybe *void
        copy_file_range: maybe *void
        lseek:           maybe *void
    }
}

#assert(#sizeof(fuse_args) == 24)
#assert(#sizeof(fuse_file_info) == 64)
#assert(#offsetof(fuse_file_info.fh) == 16)
#assert(#sizeof(fuse_context) == 40)
#assert(#offsetof(fuse_context.private_data) == 24)
#assert(#sizeof(fuse_operations) == 336)
#assert(#offsetof(fuse_operations.create) == 240)
