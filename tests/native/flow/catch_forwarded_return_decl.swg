#global private

// A declaration that is returned lives in the caller's return buffer. When it is initialized by
// 'catch f() orelse V' and 'f' fails through a forwarded 'try', the fallback must still be
// written to that buffer: the failed call never handed its address back.

struct Owned
{
    buffer: maybe *u8
    count:  u64
    cap:    u64
}

struct Pair
{
    first:  Owned
    second: Owned
}

func produce(data: *const Owned)->Owned fail
{
    var result: Owned
    result.count = 5
    if data.count > 1
    {
        fail 7
    }

    return result
}

func forward(data: *const Pair)->Owned fail
{
    let value = try produce(ref data.second)
    return value
}

func recover(data: *const Pair, failures: *u64)->Owned
{
    let result = catch forward(data) orelse Owned{count: 42}
    deref failures += 1
    return result
}

// 'victim' stays live across the call in a register the failure path used to write through.
#[Swag.NoInline]
func probe(victim: *Owned, data: *const Pair)->u64
{
    var failures: u64
    let fallback = recover(data, ref failures)
    return fallback.count + failures * 100 + victim.count * 1000 + victim.cap * 10000
}

#test
{
    var data:   Pair
    var victim: Owned
    data.second.count = 2
    victim.count      = 2
    victim.cap        = 3
    Swag.require(probe(ref victim, ref data) == 32142)
    Swag.require(data.second.count == 2)
    Swag.require(victim.buffer == null)
}
