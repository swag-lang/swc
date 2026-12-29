#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Record { first, second, third: u64 }

#[Swag.NoInline]
func buildRow(n: u64)->Record => {n, 2, 3}

#[Swag.NoInline]
func consume(row: Record, sink: *u64)->u64 fail
{
    deref sink = row.second
    if row.first == 0
    {
        fail 1_s32
    }

    return row.first + row.third
}

#[Swag.NoInline]
func readRow(n: u64, sink: *u64)->u64 fail
{
    let row = buildRow(n)
    return try consume(row, sink)
}

// The caller owns the result slot on both exits. The callee writes only to sink.
#test
{
    var sink:  u64
    var error: Swag.Error
    discard catch readRow(0, ref sink) into error
    Swag.require(error.value() != null and sink == 2)
    sink = 0
    Swag.require((expect readRow(7, ref sink)) == 10 and sink == 2)
}

// Passing the result slot itself as the second argument still needs a guard.
#[Swag.NoInline]
func overlap(n: u64)->u64 fail
{
    var row = buildRow(n)
    return try consume(row, ref row.first)
}

#test
{
    for n in [0_u64, 7]
    {
        let caught = Swag.catchPanic(func|n|() { discard catch overlap(n) })
        Swag.require(caught.raised)
    }
}
