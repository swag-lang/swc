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
alias LambdaDefaultBool     = func(flag: bool = true)->bool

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

func invokeBinary(cb: LambdaBinaryPredicate, left: s32, right: s32)->bool
{
    return cb(left, right)
}

func invokeDefaulted(cb: LambdaDefaultUnary)->s32
{
    return cb() * 100 + cb(4) * 10 + cb(value: 2)
}

func relayUnary(cb: LambdaUnary)->LambdaUnary
{
    return cb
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

func plusTen(value: s32)->s32     => value + 10
func squareValue(value: s32)->s32 => value * value

#test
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

    var holder:    LambdaHolder        = LambdaHolder{cb: cb}
    var callbacks: [2] LambdaAggregate = [holder.cb, cb]

    let direct = cb({base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    discard direct
    let held = holder.cb({base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    discard held
    let res0     = callbacks[0]({base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    let viaArray = callbacks[1]({base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    discard viaArray
    let viaHeldInvoke = invokeAggregate(holder.cb, {base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    discard viaHeldInvoke
    let viaArray0Invoke = invokeAggregate(callbacks[0], {base: 7, step: 9, marks: [3_u16, 4_u16, 5_u16]}, [10, 20, 30, 40], 6)
    discard viaArray0Invoke
    let res1 = invokeAggregate(callbacks[1], {base: 1, step: 2, marks: [8_u16, 9_u16, 10_u16]}, [5, 6, 7, 8], 4)

    Swag.require(res0.total == 63)
    Swag.require(res0.mirrored[0] == 40)
    Swag.require(res0.mirrored[3] == 10)
    Swag.require(res0.pair.a == 13)
    Swag.require(res0.pair.b == 5)

    Swag.require(res1.total == 18)
    Swag.require(res1.mirrored[0] == 8)
    Swag.require(res1.pair.a == 11)
    Swag.require(res1.pair.b == 10)
}

#test
{
    let explicit = func(pair: LambdaPair, values: [4] s32)->[4] s32
    {
        #assert(#typeof(pair) == LambdaPair)
        #assert(#typeof(values) == #type [4] s32)
        return [values[0] + pair.a, values[1] + pair.b, values[2] - pair.a, values[3] - pair.b]
    }

    let result = explicit({a: 2, b: 5}, [10, 20, 30, 40])
    Swag.require(result[0] == 12)
    Swag.require(result[1] == 25)
    Swag.require(result[2] == 28)
    Swag.require(result[3] == 35)
}

#test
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
    Swag.require(result == 60_u64)
}

#test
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
    Swag.require(result == 102)
}

#test
{
    var cb: maybe LambdaUnary
    Swag.require(cb == null)

    cb = ref plusTen
    Swag.require(cb(5) == 15)

    cb = func(value) => value - 3
    Swag.require(cb(9) == 6)
    Swag.require(cb != null)
}

#test
{
    Swag.require(invokeUnary(func(value) => value * value, 4) == 16)
    Swag.require(invokeUnary(value: 5, cb: func(value) { return value + value }) == 10)
    Swag.require(invokeUnary(func(value: s32)->s32 { return value - 1 }, 8) == 7)
    Swag.require(invokeBinary(func(left, right) => left <= right, 4, 4))
    Swag.require(not invokeBinary(func(left: s32, right: s32)->bool { return left > right }, 4, 9))
}

#test
{
    var predicate: LambdaBinaryPredicate

    predicate = func(left, right) => left == right
    Swag.require(predicate(10, 10))
    Swag.require(not predicate(10, 11))

    predicate = func(left, right)
    {
        return left != right
    }

    Swag.require(predicate(20, 120))
    Swag.require(not predicate(20, 20))
}

#test
{
    let relayed = relayUnary(func(value) => value * 3)

    Swag.require(relayed(6) == 18)
}

#test
{
    let local = func(flag = true) => flag

    Swag.require(local())
    Swag.require(not local(false))
}

#test
{
    var bound: func(flag: bool = true)->bool
    bound = func(flag)
    {
        return flag
    }

    Swag.require(bound())
    Swag.require(not bound(false))
    Swag.require(bound(true))
    Swag.require(not bound(flag: false))
}

#test
{
    let defaulted: LambdaDefaultCategoryFn = func(category) => category

    Swag.require(defaulted() == LambdaDefaultCategory.Effects)
    Swag.require(defaulted(LambdaDefaultCategory.Default) == LambdaDefaultCategory.Default)
    Swag.require(defaulted(category: LambdaDefaultCategory.Default) == LambdaDefaultCategory.Default)
}

#test
{
    let increment: LambdaDefaultUnary = func(value) => value + 1
    let invert:    LambdaDefaultBool  = func(flag) => not flag

    Swag.require(increment() == 12)
    Swag.require(increment(8) == 9)
    Swag.require(increment(value: 3) == 4)
    Swag.require(invokeDefaulted(increment) == 1253)

    Swag.require(not invert())
    Swag.require(invert(false))
    Swag.require(not invert(flag: true))
}

#test
{
    let cb: LambdaDefaultUnary = func(value) => value * 2
    Swag.require(cb() == 22)
    Swag.require(cb(6) == 12)
    Swag.require(cb(value: 3) == 6)
    Swag.require(invokeDefaulted(cb) == 2284)
}

#test
{
    let seedDefaulted: LambdaDefaultUnary  = func(value) => value + 1
    var holder:        LambdaRuntimeHolder = LambdaRuntimeHolder{
        unary: func(value) => value + 4,
        predicate: func(left, right) => left == right,
        defaulted: func(value) => value + 5
        }

    let explicit = LambdaRuntimeHolder{
        unary: func(value) => value - 2,
        predicate: func(left, right) => left < right,
        defaulted: seedDefaulted
        }

    holder.unary     = func(value) => value * 5
    holder.predicate = func(left, right) => left >= right
    holder.defaulted = func(value) => value - 1

    Swag.require(holder.unary(4) == 20)
    Swag.require(holder.predicate(9, 9))
    Swag.require(not holder.predicate(2, 7))
    Swag.require(holder.defaulted() == 10)
    Swag.require(holder.defaulted(8) == 7)
    Swag.require(holder.defaulted(value: 6) == 5)
    Swag.require(explicit.unary(7) == 5)
    Swag.require(explicit.predicate(3, 8))
    Swag.require(not explicit.predicate(8, 3))
    Swag.require(explicit.defaulted() == 12)
}

#test
{
    var callbacks: [3] LambdaUnary = [
        func(value) => value + 1,
        func(value) => value * 2,
        func(value) => value - 3
        ]
    callbacks[1] = func(value)
    {
        return value * 4
    }
    callbacks[2] = ref squareValue

    Swag.require(callbacks[0](4) == 5)
    Swag.require(callbacks[1](4) == 16)
    Swag.require(callbacks[2](5) == 25)
}

#test
{
    let direct = invokeDefaulted(func(value) => value + 2)
    Swag.require(direct == 1364)
}

#test
{
    let doubled   = makeDouble()
    let defaulted = makeDefaulted()

    Swag.require(doubled(7) == 14)
    Swag.require(defaulted() == 33)
    Swag.require(defaulted(5) == 15)
}

#test
{
    let holder = makeRuntimeHolder()
    let nested = makeArrayHolder()

    Swag.require(holder.unary(3) == 7)
    Swag.require(holder.predicate(2, 5))
    Swag.require(not holder.predicate(8, 1))
    Swag.require(holder.defaulted() == 13)
    Swag.require(holder.defaulted(6) == 8)

    Swag.require(nested.callbacks[0](5) == 6)
    Swag.require(nested.callbacks[1](5) == 10)
}
