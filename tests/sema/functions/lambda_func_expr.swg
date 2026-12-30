#global private

struct LambdaPair
{
    a: s32
    b: s32
}

struct LambdaPayload
{
    base:  s32
    step:  s32
    marks: [3] u16
}

struct LambdaResult
{
    total:    s64
    mirrored: [4] s32
    pair:     LambdaPair
}

alias LambdaAggregate       = func(LambdaPayload, [4] s32, any)->LambdaResult
alias LambdaTypedVariadic   = func(LambdaPair, [2] u16, LambdaPayload...)->u64
alias LambdaUntypedVariadic = func(bool, ...)->s32
alias LambdaUnary           = func(s32)->s32
alias LambdaBinaryPredicate = func(s32, s32)->bool
alias LambdaDefaultUnary    = func(value: s32 = 11)->s32
alias LambdaDefaultBool     = func(bool)->bool

enum LambdaDefaultCategory
{
    Default
    Effects
}

alias LambdaDefaultCategoryFn = func(category = LambdaDefaultCategory.Effects)->LambdaDefaultCategory

struct LambdaHolder
{
    cb: LambdaAggregate
}

struct LambdaRuntimeHolder
{
    unary:     LambdaUnary
    predicate: LambdaBinaryPredicate
    defaulted: LambdaDefaultUnary
}

struct LambdaArrayHolder
{
    callbacks: [2] LambdaUnary
}

func invokeAggregate(cb: LambdaAggregate, payload: LambdaPayload, values: [4] s32, boxed: any)->LambdaResult
{
    return cb(payload, values, boxed)
}

func invokeUnary(cb: LambdaUnary, value: s32)->s32
{
    return cb(value)
}

func makeDouble()->LambdaUnary
{
    return func(value) => value + value
}

func makeDefaulted()->LambdaDefaultUnary
{
    return func(value) => value * 3
}

func makeRuntimeHolder()->LambdaRuntimeHolder
{
    return {
        unary: func(value) => value + 4,
        predicate: func(left, right) => left < right,
        defaulted: func(value) => value + 2
        }
}

func makeArrayHolder()->LambdaArrayHolder
{
    return {
        callbacks: [
            func(value) => value + 1,
            func(value) => value * 2
        ]
        }
}

func semaTest001()
{
    let cb: LambdaAggregate = func(payload, values, boxed)
    {
        #assert(#typeof(payload) == LambdaPayload)
        #assert(#typeof(values) == #type [4] s32)
        #assert(#typeof(boxed) == any)

        return {
            total: cast(s64, payload.base) + cast(s64, values[0]) + cast(s64, values[3]) + cast(s64, assume cast(s32, boxed)),
            mirrored: [values[3], values[2], values[1], values[0]],
            pair: {a: payload.step + cast(s32, payload.marks[1]), b: cast(s32, payload.marks[2])}
            }
    }

    var holder: LambdaHolder = LambdaHolder{cb: cb}
    let result = invokeAggregate(holder.cb, {base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    #assert(#typeof(result) == LambdaResult)
    #assert(#typeof(result.mirrored) == #type [4] s32)
}

func semaTest002()
{
    let explicit = func(pair: LambdaPair, values: [4] s32)->[4] s32
    {
        #assert(#typeof(pair) == LambdaPair)
        #assert(#typeof(values) == #type [4] s32)
        return [values[0] + pair.a, values[1] + pair.b, values[2] - pair.a, values[3] - pair.b]
    }

    let result = explicit({a: 2, b: 5}, [10, 20, 30, 40])
    #assert(#typeof(result) == #type [4] s32)
}

func semaTest003()
{
    let cb: LambdaTypedVariadic = func(pair, marks, payloads)->u64
    {
        #assert(#typeof(pair) == LambdaPair)
        #assert(#typeof(marks) == #type [2] u16)
        #assert(#typeof(payloads[0]) == LambdaPayload)

        var acc: u64 = cast(u64, pair.a) + cast(u64, pair.b) + cast(u64, marks[0]) + cast(u64, marks[1])
        for payload, index in payloads
        {
            acc += cast(u64, payload.base) + cast(u64, payload.marks[index])
        }

        return acc
    }

    let result = cb(
        {a: 3, b: 4},
        [8_u16, 9_u16],
        {base: 10, step: 1, marks: [1_u16, 2_u16, 3_u16]},
        {base: 20, step: 2, marks: [4_u16, 5_u16, 6_u16]})
    #assert(#typeof(result) == u64)
}

func semaTest004()
{
    let cb: LambdaUntypedVariadic = func(flag, values)->s32
    {
        #assert(#typeof(flag) == bool)
        #assert(#nameof(#typeof(values[0])) == "any")
        #assert(#nameof(#typeof(values[1])) == "any")
        #assert(#nameof(#typeof(values[2])) == "any")

        let text = assume cast(string, values[2])
        return assume cast(s32, values[0]) + assume cast(s32, values[1]) + cast(s32, text[1]) + cast(s32, flag)
    }

    let result = cb(true, 4, 7, "AZ")
    #assert(#typeof(result) == s32)
}

func semaTest005()
{
    let direct = invokeUnary(func(value)
    {
        #assert(#typeof(value) == s32)
        return value * value
    }, 4)

    let named = invokeUnary(value: 3, cb: func(value)
    {
        #assert(#typeof(value) == s32)
        return value + value
    })

    #assert(#typeof(direct) == s32)
    #assert(#typeof(named) == s32)
}

func semaTest006()
{
    var predicate: LambdaBinaryPredicate

    predicate = func(left, right) => left == right
    #assert(#typeof(predicate) == LambdaBinaryPredicate)

    predicate = func(left, right)
    {
        #assert(#typeof(left) == s32)
        #assert(#typeof(right) == s32)
        return left != right
    }

    #assert(#typeof(predicate) == LambdaBinaryPredicate)
}

func semaTest007()
{
    let local = func(flag = true) => flag

    var bound: func(flag: bool = true)->bool
    bound = func(flag)
    {
        #assert(#typeof(flag) == bool)
        return flag
    }

    #assert(#typeof(local) == LambdaDefaultBool)
    #assert(#typeof(bound) == LambdaDefaultBool)
}

func semaTest008()
{
    let doubled   = makeDouble()
    let defaulted = makeDefaulted()

    #assert(#typeof(doubled) == LambdaUnary)
    #assert(#typeof(defaulted) == LambdaDefaultUnary)
}

func semaTest009()
{
    let defaulted: LambdaDefaultCategoryFn = func(category) => category

    #assert(#typeof(defaulted) == LambdaDefaultCategoryFn)
}

func semaTest010()
{
    var holder: LambdaRuntimeHolder = LambdaRuntimeHolder{
        unary: func(value) => value - 2,
        predicate: func(left, right) => left >= right,
        defaulted: func(value) => value + 5
        }

    let explicit = LambdaRuntimeHolder{
        unary: func(value) => value * 3,
        predicate: func(left, right) => left == right,
        defaulted: func(value) => value - 1
        }

    #assert(#typeof(holder.unary) == LambdaUnary)
    #assert(#typeof(holder.predicate) == LambdaBinaryPredicate)
    #assert(#typeof(holder.defaulted) == LambdaDefaultUnary)
    #assert(#typeof(explicit.unary) == LambdaUnary)
    #assert(#typeof(explicit.defaulted) == LambdaDefaultUnary)
}

func semaTest011()
{
    var callbacks: [3] LambdaUnary = [
        func(value) => value + 1,
        func(value) => value * 2,
        func(value) => value - 3
        ]

    let nested = makeArrayHolder()

    #assert(#typeof(callbacks) == #type [3] LambdaUnary)
    #assert(#typeof(nested.callbacks) == #type [2] LambdaUnary)
}

func semaTest012()
{
    let holder = makeRuntimeHolder()
    #assert(#typeof(holder) == LambdaRuntimeHolder)
}
