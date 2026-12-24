#global private

// 'as e' declares a new name for the error. It is visible in the 'orelse' value and in the
// handler block of its own 'catch', and nowhere else. 'into owner' retains the error.

struct BindingError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

func bindingCount(ok: bool, code: s32)->s32 fail
{
    if not ok
    {
        fail BindingError{base: Swag.BaseError{"binding failure"}, code: code}
    }
    return 42
}

// The binding is visible in the 'orelse' value.
#test
{
    let value = catch bindingCount(false, 7) as e orelse assume cast(BindingError, e).code
    Swag.require(value == 7)

    let doubled = catch bindingCount(false, 8) as failure orelse assume cast(BindingError, failure).code * 2
    Swag.require(doubled == 16)

    let kept = catch bindingCount(true, 7) as e orelse assume cast(BindingError, e).code
    Swag.require(kept == 42)
}

// The binding is visible in the handler block of an expression and of a statement.
func bindingHandlerValue(ok: bool)->s32
{
    let value = catch bindingCount(ok, 9) as e
    {
        return -assume cast(BindingError, e).code
    }
    return value
}

#test
{
    Swag.require(bindingHandlerValue(true) == 42)
    Swag.require(bindingHandlerValue(false) == -9)

    var seen = 0
    discard catch bindingCount(false, 11) as e
    {
        seen = assume cast(BindingError, e).code
    }
    Swag.require(seen == 11)
}

// A catch that does not read the error needs no name.
#test
{
    let value = catch bindingCount(false, 7) orelse 3
    Swag.require(value == 3)

    var handled = 0
    discard catch bindingCount(false, 7)
    {
        handled = 1
    }
    Swag.require(handled == 1)
}

// Every catch names its own error. The handler of an inner catch reads its own binding and,
// as a block nested in the outer handler, the outer one as well.
#test
{
    var total = 0
    discard catch bindingCount(false, 100) as outer
    {
        total += assume cast(BindingError, outer).code
        discard catch bindingCount(false, 20) as inner
        {
            total += assume cast(BindingError, inner).code
            total += assume cast(BindingError, outer).code
        }
        total += assume cast(BindingError, outer).code
    }
    Swag.require(total == 320)
}

// Sibling catches may reuse a name: the binding ends with its catch.
#test
{
    let first  = catch bindingCount(false, 1) as e orelse assume cast(BindingError, e).code
    let second = catch bindingCount(false, 2) as e orelse assume cast(BindingError, e).code
    Swag.require(first == 1 and second == 2)
}

// The bound error propagates with 'fail'.
func bindingRethrow() fail
{
    discard catch bindingCount(false, 5) as e { fail e }
}

#test
{
    var code = 0
    catch bindingRethrow() as e { code = assume cast(BindingError, e).code }
    Swag.require(code == 5)
}

// 'into' retains the error in an existing owner. Success resets the owner.
#test
{
    var owner: Swag.Error
    let value = catch bindingCount(false, 13) into owner orelse 0
    Swag.require(value == 0 and not owner.isEmpty())
    Swag.require(assume cast(BindingError, owner.value()).code == 13)

    discard catch bindingCount(true, 13) into owner
    Swag.require(owner.isEmpty())

    discard catch bindingCount(false, 14) into owner
    Swag.require(assume cast(BindingError, owner.value()).code == 14)
}

// A catch can name the error and retain it.
#test
{
    var owner: Swag.Error
    var seen = 0
    discard catch bindingCount(false, 15) as e into owner
    {
        seen = assume cast(BindingError, e).code
    }
    Swag.require(seen == 15)
    Swag.require(assume cast(BindingError, owner.value()).code == 15)

    let value = catch bindingCount(false, 16) as e into owner orelse assume cast(BindingError, e).code
    Swag.require(value == 16)
    Swag.require(assume cast(BindingError, owner.value()).code == 16)
}

// The owner is evaluated once, before the operand.
var BindingEvaluations: s32

func bindingOwnerIndex()->u64
{
    BindingEvaluations += 1
    return 0
}

#test
{
    var owners: [1] Swag.Error
    BindingEvaluations = 0
    let value = catch bindingCount(false, 17) as e into owners[bindingOwnerIndex()] orelse assume cast(BindingError, e).code
    Swag.require(value == 17 and BindingEvaluations == 1)
    Swag.require(not owners[0].isEmpty())
}
