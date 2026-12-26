#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const SECCOMP_SET_MODE_FILTER   = 1_u32
const SECCOMP_FILTER_FLAG_TSYNC = 1_u32
const SECCOMP_RET_KILL_PROCESS  = 0x80000000_u32
const SECCOMP_RET_ALLOW         = 0x7FFF0000_u32
const SECCOMP_RET_ERRNO         = 0x00050000_u32

struct seccomp_data
{
    public
    {
        nr:   s32
        arch: u32
        instruction_pointer: u64
        args: [6] u64
    }
}

#assert(#sizeof(seccomp_data) == 64)
#assert(#offsetof(seccomp_data.args) == 16)
