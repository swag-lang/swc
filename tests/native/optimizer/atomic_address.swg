#global private

#[Swag.NoInline]
func readAt(values: [..] u64, index: u64)->u64 => Swag.atomicLoad(ref values[index + 2])

#test
{
    var values: [32] u64
    for i in values.count
    {
        values[i] = 0x1234567800000000_u64 + cast(u64, i)
    }

    for index in 30_u64
    {
        Swag.require(readAt(values[0 until values.count], index) == values[index + 2])
        Swag.atomicStore(ref values[index + 2], index)
        Swag.require(readAt(values[0 until values.count], index) == index)
    }
}
