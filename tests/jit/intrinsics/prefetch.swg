#global private

// Swag.prefetch runs during compile-time execution and leaves every value as it was
#test
{
    func prefetchIsInert()->bool
    {
        var data: [64] u8
        for i in 0 until data.count
        {
            data[i] = cast(u8, i)
        }

        Swag.prefetch(ref data[0])
        Swag.prefetch(ref data[32])
        Swag.prefetch(data.buffer + data.count)
        Swag.prefetch(null)

        var sum = 0_u32
        for i in 0 until data.count
        {
            sum += data[i]
        }
        return sum == 2016
    }

    const V = #run prefetchIsInert()
    #assert(V)
}
