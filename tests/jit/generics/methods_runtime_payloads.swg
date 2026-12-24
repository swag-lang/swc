#global private

struct BufferBox!{T}
{
    buffer: [*] T
    count:  u64
}

impl BufferBox
{
    mtd firstPtr()->[*] T
    {
        var ptr = .buffer
        return ptr
    }

    mtd toLocalSlice()->[..] T
    {
        var ptr = .buffer
        let len = .count
        return Swag.makeSlice(ptr, len)
    }
}

#test
{
    var values: [3] s32
    values[0] = 11
    values[1] = 22
    values[2] = 33
    var box = BufferBox!{s32}{buffer: cast([*] s32, ref values[0]), count: 3}
    let ptr = box.firstPtr()
    let sl  = box.toLocalSlice()

    Swag.require(ptr[0] == 11)
    Swag.require(sl.count == 3)
    Swag.require(sl[0] == 11)
    Swag.require(sl[2] == 33)
}
