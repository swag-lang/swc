#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Value { value, padding: u64 }

#[Swag.NoInline]
func writeScalar(target: *u64, value: u64) { deref target = value }

#[Swag.NoInline]
func writeDuringBorrow(value: Value, target: *u64)->u64
{
    writeScalar(target, 99)
    return value.value
}

// Pointer stores must work before and after a borrow, and reject an overlap while it lives.
#test
{
    var value: Value
    writeScalar(ref value.value, 31)
    Swag.require(value.value == 31)
    for _ in 2
    {
        let caught = Swag.catchPanic(func|ref value|() { discard writeDuringBorrow(value, ref value.value) })
        Swag.require(caught.raised)
        Swag.require(isBorrowReport(caught.message()))
        Swag.require(value.value == 31)
        writeScalar(ref value.value, 47)
        Swag.require(value.value == 47)
        writeScalar(ref value.value, 31)
    }
}

// The report starts with the write and the borrow: 'catchPanic' keeps 256 bytes of it.
func isBorrowReport(message: string)->bool
{
    const Prefix = "write of "
    const Middle = " bytes borrowed by "
    if message.count < Prefix.count or Swag.memcmp(message.buffer, Prefix.buffer, Prefix.count) != 0
    {
        return false
    }

    for i in message.count - Middle.count + 1
    {
        if Swag.memcmp(message.buffer + i, Middle.buffer, Middle.count) == 0
        {
            return true
        }
    }

    return false
}
