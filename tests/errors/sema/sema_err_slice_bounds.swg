#global private

struct Sliceable
{
    values: [4] s32
}

impl Sliceable
{
    mtd const opSlice(first, end: u64)->[..] const s32 => .values[first until end]
}

#test
{
    let box = Sliceable{}
    discard box[2 until 1]     // swc-expected-error {{sema_err_range_invalid_bounds}}
    discard box[0 to Swag.U64.Max]     // swc-expected-error {{safety_err_integer_overflow}}
    discard box.values[0 to Swag.U64.Max]     // swc-expected-error {{safety_err_integer_overflow}}
}
