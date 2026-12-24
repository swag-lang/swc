#global private

// A fallible function can fail with an error narrower than its result. An explicit
// aggregate fallback must fill the result storage without overwriting the smaller
// error slot or its saved return-storage pointer.
struct WideError
{
    using base: Swag.BaseError
}

struct Small
{
    a, b: u64
}

struct Big
{
    data: [64] u64
}

func makeSmall(ok: bool)->Small fail
{
    if not ok
    {
        fail WideError{base: Swag.BaseError{"nope"}}
    }
    var result: #returntype
    result.a = 1
    return result
}

func makeBig(ok: bool)->Big fail
{
    if not ok
    {
        fail WideError{base: Swag.BaseError{"nope"}}
    }
    var result: #returntype
    result.data[0]  = 1
    result.data[63] = 2
    return result
}

#test
{
    var errOutcome: Swag.Error
    let v   = catch makeSmall(false) into errOutcome orelse Small{}
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(v.a == 0)
}

#test
{
    var errOutcome: Swag.Error
    let v   = catch makeBig(false) into errOutcome orelse Big{}
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(v.data[0] == 0)
    Swag.require(v.data[63] == 0)
}

#test
{
    var errOutcome: Swag.Error
    let v   = catch makeBig(true) into errOutcome orelse Big{}
    let err = errOutcome.value()
    Swag.require(err == null)
    Swag.require(v.data[0] == 1)
    Swag.require(v.data[63] == 2)
}
