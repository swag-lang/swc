#global private
#global #[Swag.StrictSafety]

// An empty slice stays empty, and the compiler counts the same.
#test
{
    let none: [..] const u64 = []
    Swag.require(cast([..] const u8, none).count == 0)
}

const SliceWords: [..] const u32 = [1, 2]
#assert(cast([..] const u8, SliceWords).count == 8)
#assert(cast([..] const u16, SliceWords)[2] == 2)
