#global private

struct GenericResizeTracked
{
    value: s32 = 1
}

struct GenericResizeBuffer!{T}
{
    buffer:   maybe [*] T
    count:    u64
    capacity: u64
}

impl GenericResizeBuffer
{
    mtd reserve(newCapacity: u64)
    {
        .capacity = newCapacity
    }

    mtd resize(newCount: u64)
    {
        if newCount == .count
        {
            return
        }
        if newCount > .count
        {
            .reserve(newCount)
            Swag.init(.buffer + .count, newCount - .count)
        }
        else
        {
            Swag.drop(.buffer + newCount, .count - newCount)
        }

        .count = newCount
    }
}

#test
{
    var buffer: GenericResizeBuffer!{GenericResizeTracked}
    buffer.resize(0)
    Swag.require(buffer.count == 0)
}
