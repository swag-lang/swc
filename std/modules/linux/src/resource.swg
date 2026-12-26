#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const PRIO_PROCESS = 0_s32
const PRIO_PGRP    = 1_s32
const PRIO_USER    = 2_s32

const RLIMIT_CPU   = 0_s32
const RLIMIT_FSIZE = 1_s32
const RLIMIT_DATA  = 2_s32
const RLIMIT_CORE  = 4_s32
const RLIMIT_AS    = 9_s32

struct rlimit64
{
    public
    {
        rlim_cur: u64
        rlim_max: u64
    }
}

#assert(#sizeof(rlimit64) == 16)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func getpriority(which: s32, who: u32)->s32
    func setpriority(which: s32, who: u32, priority: s32)->s32
}
