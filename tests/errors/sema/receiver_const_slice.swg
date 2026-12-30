#global private

struct MutableSliceBox
{
    values: [3] s32
}

impl MutableSliceBox
{
    mtd opSlice(first, end: u64)->[..] s32 => .values[first until end]
}

func sliceReadOnly(box: *const MutableSliceBox)
{
    discard box[1 until 3]     // swc-expected-error {{'opSlice' needs a receiver of type '*MutableSliceBox', but it is called on '*const MutableSliceBox'}}
}
