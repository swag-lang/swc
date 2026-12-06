#global private

struct Pair
{
    base: s32
    step: s32
}

struct Holder
{
    cb: maybe func||(s32)->s32
}

struct Capture24
{
    a, b, c: u64
}

struct PathTarget
{
    value: s32
}

struct PathHolder
{
    target: maybe *PathTarget
}

struct PathOwner
{
    target: maybe *PathTarget
    bias:   s32
}

alias ClosureUnary   = func||(s32)->s32
alias ClosureNullary = func||()->s32

var GlobalSeed = 41

func addOne(value: s32)->s32 => value + 1
func acceptUnary(cb: ClosureUnary)->ClosureUnary => cb
func acceptNullary(cb: maybe ClosureNullary = null)->maybe ClosureNullary => cb

impl PathOwner
{
    mtd makeCallback()->ClosureNullary
    {
        return func|me.target, me.bias|()->s32 { return target!.value + bias }
    }
}

func semaTest001()
{
    var cb: maybe ClosureUnary = null
    cb = func(value: s32)->s32 { return value + 1 }
    cb = ref addOne
    let offset = 7
    cb = func|offset|(value: s32)->s32 { return offset + value }

    #assert(#typeof(cb) == maybe ClosureUnary)
}

func semaTest002()
{
    var holders: [2] Holder
    holders[0].cb = func(value: s32)->s32 { return value }

    let pair: Pair = Pair{base: 4, step: 6}
    holders[1].cb = func|pair|(value: s32)->s32 { return pair.base + pair.step + value }

    #assert(#typeof(holders[0].cb) == maybe ClosureUnary)
    #assert(#typeof(acceptUnary(unwrap holders[1].cb)) == ClosureUnary)
}

func semaTest003()
{
    let globalReader: ClosureNullary = func()->s32 { return GlobalSeed }
    let fromLambda = acceptUnary(func(value: s32)->s32 { return value * 2 })
    let fromNull   = acceptNullary()

    #assert(#typeof(globalReader) == ClosureNullary)
    #assert(#typeof(fromLambda) == ClosureUnary)
    #assert(#typeof(fromNull) == maybe ClosureNullary)
}

func semaTest004()
{
    var target: PathTarget
    var holder: PathHolder
    holder.target = ref target

    let cb: ClosureNullary = func|holder.target|()->s32 { return target!.value }
    #assert(#typeof(cb) == ClosureNullary)
}

func semaTest005()
{
    var target: PathTarget
    var owner:  PathOwner
    owner.target = ref target
    owner.bias   = 3

    let cb = owner.makeCallback()
    #assert(#typeof(cb) == ClosureNullary)
}
