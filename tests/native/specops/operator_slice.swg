#global private

struct RuntimeSliceBox
{
    values:     [5] s32
    sliceCalls: s32
    lastFirst:    u64
    lastEnd:     u64
}

impl RuntimeSliceBox
{
    #[Swag.NoInline]
    mtd opCount()->u64
    {
        return 5
    }

    #[Swag.NoInline]
    mtd opSlice(first, end: u64)->[..] s32
    {
        .sliceCalls += 1
        .lastFirst    = first
        .lastEnd     = end
        return .values[first until end]
    }
}

struct RuntimeStringSliceBox
{
    bytes: [6] u8
}

impl RuntimeStringSliceBox
{
    #[Swag.NoInline]
    mtd const opCount()->u64
    {
        return 6
    }

    #[Swag.NoInline]
    mtd const opSlice(first, end: u64)->string
    {
        let span = .bytes[first until end]
        return Swag.makeString(span.buffer, span.count)
    }
}

struct RuntimeSliceHolder
{
    value: RuntimeSliceBox
}

#test
{
    var box   = RuntimeSliceBox{values: [10, 20, 30, 40, 50]}
    let slice = box[1 to 3]

    #assert(#typeof(slice) == #type [..] s32)
    Swag.require(slice.count == 3)
    Swag.require(slice[0] == 20)
    Swag.require(slice[1] == 30)
    Swag.require(slice[2] == 40)
    Swag.require(box.sliceCalls == 1)
    Swag.require(box.lastFirst == 1)
    Swag.require(box.lastEnd == 4)
}

#test
{
    var box   = RuntimeSliceBox{values: [10, 20, 30, 40, 50]}
    let slice = box[1 until 3]

    Swag.require(slice.count == 2)
    Swag.require(slice[0] == 20)
    Swag.require(slice[1] == 30)
    Swag.require(box.sliceCalls == 1)
    Swag.require(box.lastFirst == 1)
    Swag.require(box.lastEnd == 3)
}

#test
{
    var box   = RuntimeSliceBox{values: [10, 20, 30, 40, 50]}
    let slice = box[to 2]

    Swag.require(slice.count == 3)
    Swag.require(slice[0] == 10)
    Swag.require(slice[1] == 20)
    Swag.require(slice[2] == 30)
    Swag.require(box.lastFirst == 0)
    Swag.require(box.lastEnd == 3)
}

#test
{
    var box   = RuntimeSliceBox{values: [10, 20, 30, 40, 50]}
    let slice = box[2 to]

    Swag.require(slice.count == 3)
    Swag.require(slice[0] == 30)
    Swag.require(slice[1] == 40)
    Swag.require(slice[2] == 50)
    Swag.require(box.lastFirst == 2)
    Swag.require(box.lastEnd == 5)
}

#test
{
    var box   = RuntimeSliceBox{values: [10, 20, 30, 40, 50]}
    let slice = box[to]

    Swag.require(slice.count == 5)
    Swag.require(slice[0] == 10)
    Swag.require(slice[4] == 50)
    Swag.require(box.lastFirst == 0)
    Swag.require(box.lastEnd == 5)
}

#test
{
    var holder = RuntimeSliceHolder{value: RuntimeSliceBox{values: [10, 20, 30, 40, 50]}}
    let slice  = holder.value[1 until 4]

    Swag.require(slice.count == 3)
    Swag.require(slice[0] == 20)
    Swag.require(slice[1] == 30)
    Swag.require(slice[2] == 40)
    Swag.require(holder.value.sliceCalls == 1)
    Swag.require(holder.value.lastFirst == 1)
    Swag.require(holder.value.lastEnd == 4)
}

#test
{
    const box = RuntimeStringSliceBox{bytes: [115_u8, 116_u8, 114_u8, 105_u8, 110_u8, 103_u8]}
    let middle = box[1 until 5]
    let tail   = box[2 to]
    let head   = box[to 2]

    #assert(#typeof(middle) == string)
    Swag.require(middle == "trin")
    Swag.require(tail == "ring")
    Swag.require(head == "str")
}
