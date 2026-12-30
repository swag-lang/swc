#global #[Swag.StrictSafety]
#global private

/**
# Lambdas

A lambda in Swag is a pointer to a function. This allows functions to be stored in variables,
passed as arguments, or returned from other functions—enabling functional programming patterns.
*/
#test
{
    func myFunction0() {}
    func myFunction1(x: s32) => x * x

    let ptr0: func() = ref myFunction0
    ptr0()

    let ptr1 = ref myFunction1
    Swag.require(myFunction1(2) == 4)
    Swag.require(ptr1(2) == 4)
}

/**
# Returning a Function

A function type written as a return type needs parentheses. In `->(func() fail)`,
`fail` belongs to the function that comes back. In `->(func()) fail`, it belongs
to the function that returns it.
*/
#test
{
    func read()->s32 fail => 42
    func value()->s32 => 42
    func getReader()->(func()->s32 fail) => ref read
    func getValue()->(func()->s32) fail => ref value

    let reader = getReader()
    let reading = expect reader()
    Swag.require(reading == 42)

    let callback = expect getValue()
    Swag.require(callback() == 42)
}

/**
# Null Lambdas

A lambda declared with the `?` qualifier can be null, representing an absent
function pointer. This is useful for optional callbacks or deferred initialization.
A bare lambda type is non-null and must be initialized.
*/
#test
{
    var lambda: maybe func()->bool
    Swag.require(lambda == null)
}

/**
# Using Lambdas as Function Parameters

Lambdas can be passed as arguments, enabling higher-order functions that call
other functions dynamically.
*/
#test
{
    alias Callback = func(s32)->s32
    func toDo(value: s32, ptr: Callback)->s32 => ptr(value)

    func square(x: s32) => x * x
    Swag.require(toDo(4, ref square) == 16)
}

/**
# Anonymous Functions

Anonymous (inline) functions can be defined without names for short, inline logic.
*/
#test
{
    var cb = func(x: s32)->s32 => x * x
    Swag.require(cb(4) == 16)

    cb = func(x: s32)->s32 => x * x * x
    Swag.require(cb(4) == 64)
}

/**
# Passing Anonymous Functions as Parameters

Anonymous functions can be passed directly as arguments.
*/
#test
{
    alias Callback = func(s32)->s32
    func toDo(value: s32, ptr: Callback)->s32 => ptr(value)

    Swag.require(toDo(4, func(x: s32) => x * x) == 16)
    Swag.require(toDo(4, func(x: s32) => x + x) == 8)
    Swag.require(toDo(4, func(x: s32)->s32 { return x - x }) == 0)
}

/**
# Inferred Parameter Types in Anonymous Functions

If the type is clear from context, lambda parameters can omit explicit types.
*/
#test
{
    alias Callback = func(s32)->s32
    func toDo(value: s32, ptr: Callback)->s32 => ptr(value)

    Swag.require(toDo(4, func(x) => x * x) == 16)
    Swag.require(toDo(4, func(x) => x + x) == 8)
    Swag.require(toDo(4, func(x) { return x - x }) == 0)
}

/**
# Omitting Types When Assigning Lambdas

When the variable type is known, parameter and return types can be omitted in the lambda.
*/
#test
{
    var fct: maybe func(s32, s32)->bool

    fct = func(x, y) => x == y
    Swag.require(fct(10, 10))

    fct = func(x, y) { return x != y }

    Swag.require(fct(20, 120))
}

/**
# Lambdas with Default Parameter Values

Lambdas may have parameters with default values, allowing flexible invocation.
*/
#test
{
    scope
    {
        let x = func(val = true) { Swag.assert(val == true) }
        x()
    }

    scope
    {
        var x: maybe func(val: bool = true)
        x = func(val) { Swag.assert(val == true) }

        x()
        x(true)
    }
}

/**
# Passing a Lambda That Cannot Fail

A parameter whose type allows failure also accepts a function that never fails:
calling it can only succeed. The opposite direction is rejected, because a
caller that expects no failure would have nowhere to send one. When overloads
take both forms, the one without 'fail' is chosen for a function that cannot
fail.
*/
func runChecked(step: func(s32)->s32 fail, value: s32)->s32 fail => try step(value)

func doubleIt(value: s32)->s32 => value * 2

#test
{
    let doubled = expect runChecked(ref doubleIt, 21)
    Swag.require(doubled == 42)

    let negated = expect runChecked(func(x) => -x, 5)
    Swag.require(negated == -5)
}
