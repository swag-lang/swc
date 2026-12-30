#global #[Swag.StrictSafety]
#global private

using Swag

// Each reservation writes into the caller's buffer, including when it grows by another bucket.
#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)

    var sink  = ByteSink.createMemory(ref buffer)
    let first = unwrap (expect sink.reserveMemory(3))
    Swag.require(first.count == 3)
    Slice.copy(first, "one")
    Swag.require(buffer.toString() == "one")
    Swag.require(sink.position() == 3)

    let second = unwrap (expect sink.reserveMemory(3))
    Swag.require(second.count == 3)
    Slice.copy(second, "two")
    Swag.require(Slice.equals(first, "one"))
    Swag.require(sink.position() == 6)

    expect sink.close()
    Swag.require(buffer.toString() == "onetwo")
}
