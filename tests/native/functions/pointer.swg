#global private

struct FuncData
{
    base:  s32
    delta: s32
}

alias Transform = func(FuncData, s32)->s32
alias Reducer   = func(s32...)->s32

struct TransformHolder
{
    cb: Transform
}

func addTransform(data: FuncData, extra: s32)->s32
{
    return data.base + data.delta + extra
}

func scaleTransform(data: FuncData, extra: s32)->s32
{
    return data.base * extra + data.delta
}

func sumReducer(values: s32...)->s32
{
    var result = 0
    for value in values
    {
        result += value
    }
    return result
}

func weightedReducer(values: s32...)->s32
{
    var result = 0
    for value, index in values
    {
        result += value * (cast(s32, index) + 1)
    }
    return result
}

func applyTransform(cb: Transform, data: FuncData, extra: s32)->s32
{
    return cb(data, extra)
}

#test
{
    let direct:    Transform = ref addTransform
    let alternate: Transform = ref scaleTransform

    var holder:    TransformHolder = TransformHolder{cb: ref addTransform}
    let callbacks: [2] Transform   = [ref addTransform, alternate]

    Swag.require(direct({base: 10, delta: 2}, 3) == 15)
    Swag.require(alternate({base: 10, delta: 2}, 3) == 32)
    Swag.require(holder.cb({base: 1, delta: 4}, 8) == 13)
    Swag.require(callbacks[0]({base: 5, delta: -1}, 2) == 6)
    Swag.require(callbacks[1]({base: 5, delta: -1}, 2) == 9)
    Swag.require(applyTransform(direct, {base: 7, delta: 1}, 4) == 12)
}

#test
{
    let reduce:   Reducer     = ref sumReducer
    let reducers: [2] Reducer = [reduce, ref weightedReducer]

    Swag.require(reduce(1, 2, 3, 4) == 10)
    Swag.require(reducers[0](5, 6, 7) == 18)
    Swag.require(reducers[1](2, 3, 4) == 20)
}
