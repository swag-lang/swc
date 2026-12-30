#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var builder: StrConv.StringBuilder
    builder.appendString("abc")
    builder.zeroTerminate()

    Swag.require(builder.count() == 3)
    Swag.require(isExactString(builder.toString(), "abc"))

    builder.zeroTerminate()
    Swag.require(builder.count() == 3)

    builder.appendString("def")
    Swag.require(builder.count() == 6)
    Swag.require(isExactString(builder.moveToString(), "abcdef"))

    var exactBucket: StrConv.StringBuilder
    exactBucket.setBucketSize(4)
    exactBucket.appendString("abcd")
    exactBucket.zeroTerminate()
    let bytes = unwrap exactBucket.buffer.toSlice()
    Swag.require(exactBucket.count() == 4)
    #[Swag.Trusted("zeroTerminate wrote the byte that follows the four of the text")]
    {
        Swag.require(bytes.buffer[4] == 0)
    }
}

#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    var backing: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
    {
        backing = ref allocator
    }

    scope
    {
        var builder: StrConv.StringBuilder
        builder.buffer.allocator = backing
        builder.setBucketSize(8)
        builder.appendString("first payload that spans buckets")
        let allocations = allocator.stats().countAlloc
        Swag.require(allocations > 0)

        builder.clear()
        Swag.require(builder.count() == 0)
        builder.appendString("reuse")
        Swag.require(builder.count() == 5)
        Swag.require(allocator.stats().countAlloc == allocations)
        Swag.require(isExactString(builder.toString(), "reuse"))
    }

    Swag.require(allocator.stats().countAlloc == 0)
}

#test
{
    var builder: StrConv.StringBuilder
    builder.appendRune('é')
    builder.appendAny(42)
    builder.appendFormat(":%/%/%%", "left", "right")
    builder.appendEOL()

    var expected = String.from("é42:left/right/%")
    expected.append(Env.LineEnding)
    Swag.require(isExactString(builder.toString(), expected.toString()))
    Swag.require(builder.count() == expected.count)
}

#test
{
    var builder: StrConv.StringBuilder
    builder.appendAny(42, strFormat: "X")
    Swag.require(isExactString(builder.toString(), "2A"))
    Swag.require(builder.count() == 2)
}
