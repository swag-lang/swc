#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const PR_SET_DUMPABLE     = 4_s32
const PR_SET_NO_NEW_PRIVS = 38_s32
