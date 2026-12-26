#global namespace Compress.Zstd
#global internal
#global #[Swag.StrictSafety, Swag.NeverLocks]

alias BlockMatchFinder = LzBlockMatchFinder!{17}
#assert(MaxBlock == 1_u64 << 17)

const CompactWindowLog = 22_u32
alias FrameMatchFinder = LzWindowMatchFinder!{CompactWindowLog, u64}
