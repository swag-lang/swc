#global private

struct SpecA
{
    value: s32
}

struct SpecB
{
    value: s32
}

interface I {}

struct SpecSlice
{
    values: [2] s32
}

impl SpecSlice
{
    mtd opCount()->u64 { return 2 }
    mtd opSlice(first, end: u64)->[..] s32 => .values[first until end]
}
