#global private

// A fallible function whose result type is 'rune'. A rune is integer-like but carries its
// own constant kind, so the zero result synthesized for the failure path had no
// materialization arm and lowering stopped on an internal error. Both the success value
// and the failure default must reach the caller.
struct RuneError
{
    using base: Swag.BaseError
}

func readRune(ok: bool)->rune fail
{
    if not ok
    {
        fail RuneError{base: Swag.BaseError{"nope"}}
    }
    return 'é'_rune
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect readRune(true))
    catch { value = try readRune(true) } into errOutcome
    let err = errOutcome.value()
    Swag.require(err == null)
    Swag.require(value == 'é'_rune)
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect readRune(false))
    catch { value = try readRune(false) } into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(cast(u32, value) == 0)
}
