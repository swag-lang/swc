#global private

struct MutableSliceBox
{
    values: [3] s32
}

impl MutableSliceBox
{
    mtd opSlice(lower, upper: u64)->[..] s32
    {
        return Swag.makeSlice(ref .values[lower], upper - lower + 1)
    }
}

func sliceReadOnly(box: *const MutableSliceBox)
{
    discard box[1 until 3]     // swc-expected-error {{'opSlice' needs a receiver of type '*MutableSliceBox', but it is called on '*const MutableSliceBox'}}
}
