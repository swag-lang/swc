#global private

// A value the language refuses to copy must reach an inlined by-value parameter without a copy,
// even when the ABI would pass it in a register (4 and 8 bytes) and even when generated code in
// the callee forces its parameters into homes.

#[Swag.NoCopy]
struct NoCopySmall
{
    value: u32
}

#[Swag.NoCopy]
struct NoCopyPair
{
    first:  u32
    second: u32
}

#[Swag.NoCopy]
struct NoCopyWide
{
    first:  u64
    second: u64
    third:  u64
}

interface IScore
{
    mtd const score()->u32
}

impl IScore for NoCopySmall
{
    mtd const impl score()->u32 => .value * 3
}

impl IScore for NoCopyPair
{
    mtd const impl score()->u32 => .first + .second
}

// The `#ast` branch makes the callee read its parameter through generated code, which forces a
// home for every parameter of an ordinary inline.
#[Swag.Inline]
func scoreOf!{T}(value: T)->u32
{
    #static if #defined(T.IScore)
    {
        #ast("return ", #typeof(T).fullname, ".IScore.score(value)")
    }
    else
    {
        return cast(u32, #sizeof(T))
    }
}

#[Swag.Inline]
func plain!{T}(value: T)->u32
{
    #static if #sizeof(T) == 4
    {
        return deref cast(*const u32, ref value)
    }
    else
    {
        return cast(u32, #sizeof(T))
    }
}

func scoreCaller(value: *NoCopySmall)->u32 => scoreOf(deref value)

#test
{
    var small = NoCopySmall{7}
    var pair  = NoCopyPair{3, 4}
    var wide  = NoCopyWide{1, 2, 3}

    Swag.require(scoreOf(small) == 21)
    Swag.require(scoreOf(pair) == 7)
    Swag.require(scoreOf(wide) == 24)
    Swag.require(scoreCaller(ref small) == 21)

    Swag.require(plain(small) == 7)
    Swag.require(plain(pair) == 8)
    Swag.require(plain(wide) == 24)
}

// The borrowed parameter reads the caller's storage: a later change is seen by the next call and
// an earlier call saw the value of its own time.
#test
{
    var small = NoCopySmall{1}
    var total = 0_u32
    for i in 5
    {
        small.value = cast(u32, i)
        total       += scoreOf(small)
    }

    Swag.require(total == 30)
}
