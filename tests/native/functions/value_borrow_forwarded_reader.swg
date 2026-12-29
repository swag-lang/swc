#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Pair { low, high, extra: u64 }

#[Swag.NoInline]
func readAfterStore(source: *const Pair, sink: *u64)->u64
{
    deref sink = source.low
    return source.high
}

#[Swag.NoInline]
func forward(value: Pair, sink: *u64)->u64 => readAfterStore(ref value, sink)

#test
{
    let value = Pair{37, 43, 53}
    var sink: u64
    Swag.require(forward(value, ref sink) == 43 and sink == 37)
}

// A write through an alias provided separately must still fail before it changes the value.
#test
{
    var value  = Pair{37, 43, 53}
    let caught = Swag.catchPanic(func|ref value|() { discard forward(value, ref value.high) })
    Swag.require(caught.raised and value.high == 43)
}

// A forwarded address can also be the destination in the last function.
#[Swag.NoInline]
func change(source: *const Pair)
{
    cast #unconst(*Pair, source).high = 59
}

#[Swag.NoInline]
func expose(value: Pair)->u64
{
    change(ref value)
    return value.high
}

#test
{
    let caught = Swag.catchPanic(func() {
        var local = Pair{37, 43, 53}
        discard expose(local)
    })
    Swag.require(caught.raised)
}
