#global private

struct JitPresentEmptySliceDefault
{
    value: [..] const u8 = ""
}

const JIT_PRESENT_EMPTY_STRING_SLICE:  [..] const u8               = ""
const JIT_PRESENT_EMPTY_CSTRING:       const cstring               = cast(const cstring, ("").buffer)
const JIT_PRESENT_EMPTY_CSTRING_SLICE: [..] const u8               = cast([..] const u8, JIT_PRESENT_EMPTY_CSTRING)
const JIT_PRESENT_EMPTY_SLICE_DEFAULT: JitPresentEmptySliceDefault = JitPresentEmptySliceDefault{}
const JIT_MISSING_EMPTY_SLICE:         maybe [..] const u8         = null

func jitPresentEmptySlices()->bool
{
    let direct:      [..] const u8 = ""
    let ctext:       const cstring = cast(const cstring, ("").buffer)
    let fromCString: [..] const u8 = cast([..] const u8, ctext)
    var fromDefault: JitPresentEmptySliceDefault

    return JIT_PRESENT_EMPTY_STRING_SLICE.count == 0 and
           JIT_PRESENT_EMPTY_STRING_SLICE.buffer != null and
           JIT_PRESENT_EMPTY_CSTRING_SLICE.count == 0 and
           JIT_PRESENT_EMPTY_CSTRING_SLICE.buffer != null and
           JIT_PRESENT_EMPTY_SLICE_DEFAULT.value.count == 0 and
           JIT_PRESENT_EMPTY_SLICE_DEFAULT.value.buffer != null and
           JIT_MISSING_EMPTY_SLICE.count == 0 and
           JIT_MISSING_EMPTY_SLICE.buffer == null and
           direct.count == 0 and
           direct.buffer != null and
           fromCString.count == 0 and
           fromCString.buffer != null and
           fromDefault.value.count == 0 and
           fromDefault.value.buffer != null
}

#test
{
    Swag.require(jitPresentEmptySlices())
}
