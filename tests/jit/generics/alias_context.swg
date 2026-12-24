#global private

func freeAccepts!{T, U}(first: T, second: U)->bool
{
    return #typeof(first) == T and #typeof(second) == U and first == true and second == 2.5_f32
}

struct Box!{T}
{
    value: T
}

alias GenericFreeAlias = freeAccepts
alias GenericBoxAlias  = Box
alias GenericBoxAlias2 = GenericBoxAlias

func functionLocalAliasBox!{U}(value: U)->U
{
    struct Local
    {
        item: GenericBoxAlias2
    }

    var data: Local
    data.item.value = value
    return data.item.value
}

struct WrapperAliasBox!{U}
{
    item: GenericBoxAlias2
}

struct Vector3!{T}
{
    x: T
    y: T
    z: T
}

impl Vector3
{
    func dot(a: Vector3!{T}, b: Vector3!{T})->T
    {
        return a.x * b.x + a.y * b.y + a.z * b.z
    }
}

alias VectorAlias  = Vector3
alias VectorAlias2 = VectorAlias

func choose(_: bool, _: f32)->s32
{
    return 1
}

func choose!{T, U}(value: T, other: U)->bool
{
    return #typeof(value) == T and #typeof(other) == U and value == true and other == 0.0_f32
}

#test
{
    let ok                              = GenericFreeAlias!{bool}(true, 2.5_f32)
    let local                           = functionLocalAliasBox!{u16}(12)
    let boxed:   GenericBoxAlias!{bool} = {value: true}
    let wrapped: WrapperAliasBox!{f32}  = {item: {value: 3.5}}

    #assert(#typeof(ok) == bool)
    #assert(#typeof(local) == u16)
    #assert(#typeof(boxed.value) == bool)
    #assert(#typeof(wrapped.item.value) == f32)
    Swag.require(ok)
    Swag.require(local == 12_u16)
    Swag.require(boxed.value == true)
    Swag.require(wrapped.item.value == 3.5_f32)
}

#test
{
    var a: VectorAlias2!{s32} = {x: 1, y: 2, z: 3}
    var b: VectorAlias2!{s32} = {x: 4, y: 5, z: 6}
    let d                     = VectorAlias2!{s32}.dot(ref a, ref b)
    let picked                = choose!{bool}(true, 0.0_f32)

    #assert(#typeof(d) == s32)
    #assert(#typeof(picked) == bool)
    Swag.require(d == 32)
    Swag.require(picked)
}
