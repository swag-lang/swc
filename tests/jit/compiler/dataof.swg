#global private

struct DataOfSpecBuffer
{
    data: [3] s32
}

impl DataOfSpecBuffer
{
    mtd opData()->[*] s32
    {
        return ref .data[0]
    }
}

struct ConstDataOfSpecBuffer
{
    data: [2] u8
}

impl ConstDataOfSpecBuffer
{
    mtd const opData()->[*] const u8
    {
        return ref .data[0]
    }
}

#test
{
    func mutateThroughSpecOp()->s32
    {
        var value: DataOfSpecBuffer = DataOfSpecBuffer{data: [11, 22, 33]}
        let p = value.buffer
        p[1] = 44
        return p[0] + p[1] + value.data[2]
    }

    const V0 = #run mutateThroughSpecOp()
    #assert(V0 == 88)
}

#test
{
    func readConstThroughSpecOp()->u32
    {
        const value: ConstDataOfSpecBuffer = ConstDataOfSpecBuffer{data: [3_u8, 5_u8]}
        let p = value.buffer
        return cast(u32, p[0]) + cast(u32, p[1])
    }

    const V0 = #run readConstThroughSpecOp()
    #assert(V0 == 8_u32)
}
