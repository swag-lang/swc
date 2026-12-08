#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global namespace Compress.Zstd
#global internal

alias BlockMatchFinder = LzBlockMatchFinder!{17}
#assert(MaxBlock == 1_u64 << 17)

const CompactWindowLog = 22_u32
alias FrameMatchFinder = LzWindowMatchFinder!{CompactWindowLog, u64}
