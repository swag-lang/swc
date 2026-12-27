#global private

struct SlicePair
{
    x, y: u32
}

// A cast to smaller elements shows the same bytes, as the one of an array does.
#test
{
    let pairs: [3] SlicePair        = [{1, 2}, {3, 4}, {5, 6}]
    let slice: [..] const SlicePair = pairs
    let bytes = cast([..] const u8, slice)
    Swag.require(bytes.count == 24 and bytes.count == cast([..] const u8, pairs).count)
    Swag.require(bytes[0] == 1 and bytes[4] == 2 and bytes[20] == 6)
    let words = cast([..] const u32, slice)
    Swag.require(words.count == 6 and words[5] == 6)
    Swag.require(cast([..] const u8, slice[1 until 3]).count == 16)
}

// The view can be written, and the elements of one size keep their number.
#test
{
    var numbers: [2] u32  = [0, 0]
    let slice:   [..] u32 = numbers
    let halves = cast([..] u16, slice)
    halves[3] = 1
    Swag.require(halves.count == 4 and numbers[1] == 0x1_0000)
    Swag.require(cast([..] const s32, slice).count == 2 and cast([..] const f32, slice).count == 2)
}

// An empty slice stays empty, and the compiler counts the same.
#test
{
    let none: [..] const u64 = []
    Swag.require(cast([..] const u8, none).count == 0)
}

const SliceWords: [..] const u32 = [1, 2]
#assert(cast([..] const u8, SliceWords).count == 8)
#assert(cast([..] const u16, SliceWords)[2] == 2)
