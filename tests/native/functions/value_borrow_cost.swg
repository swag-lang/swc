#global if #hastag("MeasureValueBorrow")
#global private
#global #[Swag.Safety(.All, false)]
#global #[Swag.Safety(.ValueBorrow, #hastag("ValueBorrowOn"))]

// Run explicitly with the Win32 module API and MeasureValueBorrow; normal suites omit it.
// Only ValueBorrow changes between samples. Timing is evidence, never a test threshold.
func monotonicTicks()->u64
{
    var counter: u64
    Win32.QueryPerformanceCounter(cast(*Win32.LARGE_INTEGER, ref counter))
    return counter
}

func monotonicFrequency()->u64
{
    var frequency: u64
    Win32.QueryPerformanceFrequency(cast(*Win32.LARGE_INTEGER, ref frequency))
    return frequency
}

struct Small { first, second: u64 }
struct Block { values: [128] u64 }

#[Swag.NoInline]
func smallCall(value: Small, output: *u64)->u64
{
    deref output = value.first + 1
    return value.first + value.second
}

#[Swag.NoInline]
func blockCall(value: Block, output: *u64)->u64
{
    var total: u64
    for index in 128
    {
        total += value.values[index]
    }
    deref output = total
    return total
}

#test
{
    for _ in 5
    {
        var value:    Small = Small{17, 19}
        var output:   u64
        var checksum: u64
        let start = monotonicTicks()
        for _ in 2_000_000
        {
            checksum += smallCall(value, ref output)
        }
        let elapsed = monotonicTicks() - start
        Swag.print("small ticks=", elapsed, " frequency=", monotonicFrequency(), "\n")
        if checksum != 72_000_000 or output != 18
        {
            Swag.panic("small checksum", #curlocation)
        }
    }
}

#test
{
    for _ in 5
    {
        var value: Block
        for index in 128
        {
            value.values[index] = index
        }
        var output:   u64
        var checksum: u64
        let start = monotonicTicks()
        for _ in 50_000
        {
            checksum += blockCall(value, ref output)
        }
        let elapsed = monotonicTicks() - start
        Swag.print("block ticks=", elapsed, " frequency=", monotonicFrequency(), "\n")
        if checksum != 406_400_000 or output != 8128
        {
            Swag.panic("block checksum", #curlocation)
        }
    }
}

#[Swag.NoInline]
func scalarStore(output: *u64, value: u64) { deref output = value }

#[Swag.NoInline]
func activeStores(value: Small, output: *u64)->u64
{
    for index in 2_000_000
    {
        scalarStore(output, index)
    }
    return value.first + value.second + deref output
}

#test
{
    for _ in 5
    {
        var output: u64
        let start = monotonicTicks()
        for index in 2_000_000
        {
            scalarStore(ref output, index)
        }
        let elapsed = monotonicTicks() - start
        Swag.print("empty-write ticks=", elapsed, " frequency=", monotonicFrequency(), "\n")
        if output != 1_999_999
        {
            Swag.panic("empty-write checksum", #curlocation)
        }
    }
}

#test
{
    for _ in 5
    {
        var value:  Small = Small{17, 19}
        var output: u64
        let start         = monotonicTicks()
        let checksum      = activeStores(value, ref output)
        let elapsed       = monotonicTicks() - start
        Swag.print("active-write ticks=", elapsed, " frequency=", monotonicFrequency(), "\n")
        if checksum != 2_000_035 or output != 1_999_999
        {
            Swag.panic("active-write checksum", #curlocation)
        }
    }
}
