#global if #command == Swag.CompilerCommand.Test
#global #[Swag.Safety(.ValueBorrow, true)]
#global private
using BorrowLibrary

func hasPrefix(text, prefix: string)->bool => text.count >= prefix.count and Swag.memcmp(text.buffer, prefix.buffer, prefix.count) == 0

// The report names the write, the borrow, and the parameter that holds it.
func mustReject(action: func||())
{
    let caught = Swag.catchPanic(action)
    Swag.require(caught.raised)
    Swag.require(hasPrefix(caught.message(), "write of 8 bytes conflicts with the 24 bytes borrowed by "))
}
#[Swag.NoInline]
func localWrite(target: *Value) { target.first = 0 }
#[Swag.NoInline]
func localRead(value: Value, target: *Value)->u64
{
    BorrowLibrary.write(target)
    return value.first
}

// The write and its active borrow may be emitted by different artifacts in either direction.
#test
{
    var value: Value = {first: 263}
    mustReject(func|ref value|() { discard localRead(value, ref value) })
    Swag.require(value.first == 263)
    let observed = localRead(#copy value, ref value)
    Swag.require(observed == 263 and value.first == 0)
}
#test
{
    var value: Value = {first: 269}
    mustReject(func|ref value|() { discard readAfterCallback(value, ref localWrite, ref value) })
    Swag.require(value.first == 269)
    let observed = readAfterCallback(#copy value, ref localWrite, ref value)
    Swag.require(observed == 269 and value.first == 0)
}
#test
{
    var value: Value = {first: 271}
    var other: Value = {first: 277}
    let observed     = readAfterCallback(value, ref localWrite, ref other)
    Swag.require(observed == 271 and value.first == 271 and other.first == 0)
    BorrowLibrary.write(ref value)
    Swag.require(read(value) == 0)
}

// Only the DLL registers this borrow; the unchecked forwarding frame adds no record.
#[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
func fromUncheckedCaller(value: Value, target: *Value)->u64 => readAfterCallback(value, ref localWrite, target)

#test
{
    var value: Value = {first: 281}
    mustReject(func|ref value|() { discard fromUncheckedCaller(value, ref value) })
    Swag.require(value.first == 281)
}
