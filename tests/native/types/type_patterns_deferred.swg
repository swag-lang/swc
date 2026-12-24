#global private

#[Swag.NoInline]
func raiseDeferredPatternError() fail
{
    fail 7_s32
}

// Catch handlers are emitted separately from their managed expression.
#test
{
    var matched = false
    catch raiseDeferredPatternError()
    {
        if Swag.getContext().curError is s32 as error
        {
            matched = deref error == 7
        }
    }
    Swag.require(matched)
}

#[Swag.NoInline]
func deferredPatternBinding(value: s32, result: *s32, early: bool)
{
    defer
    {
        let boxed: any = ref value
        if boxed is s32 as number where deref number > 0
        {
            deref result += deref number
        }
    }
    if early
    {
        return
    }
}

// One deferred binding is emitted on two exit paths; neither address can serve the other.
#test
{
    var result = 0
    deferredPatternBinding(7, ref result, true)
    deferredPatternBinding(11, ref result, false)
    Swag.require(result == 18)
}

// Switch condition bindings use the same stack-address materialization as if bindings.
#test
{
    var result = 0
    catch raiseDeferredPatternError()
    {
        let error = Swag.getContext().curError
        switch error
        {
        case s64:
            result = -1
        case s32 as number where deref number == 7:
            result = deref number
        default:
            result = -2
        }
    }
    Swag.require(result == 7)
}
