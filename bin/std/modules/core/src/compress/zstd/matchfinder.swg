#global namespace Compress.Zstd
#global internal

const CompactWindowLog = 19_u32
alias FrameMatchFinder = LzWindowMatchFinder!{CompactWindowLog, u64}
