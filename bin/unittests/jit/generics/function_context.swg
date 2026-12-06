#global private

struct Box!{T}
{
    value: T
}

struct Buffer!{T, N: s32}
{
    values: [N] T
}

struct MiddleDefaultBox!{T, U = string, V}
{
    first:  T
    second: U
    third:  V
}

struct PrefixDefaultBuffer!{N: s32 = 2, T}
{
    values: [N] T
}

func functionLocalImplicitRenamedBox!{U}(value: U)->U
{
    struct Local
    {
        item: Box
    }

    var data: Local
    data.item.value = value
    return data.item.value
}

func functionLocalImplicitRenamedBuffer!{U, M: s32}()->U
{
    struct Local
    {
        item: Buffer
    }

    var data: Local
    data.item.values[0] = cast(U, M)
    return data.item.values[0]
}

func functionLocalRenamedPartialBox!{A, B}(first: A, third: B)->B
{
    struct Local
    {
        item: MiddleDefaultBox!{A}
    }

    var data = Local{item: {first: first, second: "ok", third: third}}
    return data.item.third
}

func functionLocalRenamedExplicitPrefixValue!{U}()->U
{
    struct Local
    {
        item: PrefixDefaultBuffer!{3}
    }

    var data: Local
    data.item.values[2] = cast(U, 21)
    return data.item.values[2]
}

func functionReturnOnlyFactory!{T}(value: s32)->T
{
    return cast(T, value)
}

func functionReturnOnlyForward!{T}(value: s32)->T
{
    return functionReturnOnlyFactory(value)
}

struct MethodTypeShadowHolder!{T} {}

impl MethodTypeShadowHolder
{
    func localUsesMethodType!{T}(value: T)->T
    {
        struct Local
        {
            item: Box
        }

        var data: Local
        data.item.value = value
        return data.item.value
    }
}

struct MethodConstShadowHolder!{T, N: s32} {}

impl MethodConstShadowHolder
{
    func localUsesMethodConst!{N: s32}(const me)->s32
    {
        struct Local
        {
            item: Buffer
        }

        let data: Local
        return #sizeof(data.item.values) / #sizeof(T)
    }
}

#test
{
    let value     = functionLocalImplicitRenamedBox!{u16}(12)
    let first     = functionLocalImplicitRenamedBuffer!{u8, 4}()
    let tail      = functionLocalRenamedPartialBox!{bool, f32}(true, 4.5)
    let explicit  = functionLocalRenamedExplicitPrefixValue!{s64}()
    let forwarded = functionReturnOnlyForward!{u16}(12)

    #assert(#typeof(value) == u16)
    #assert(#typeof(first) == u8)
    #assert(#typeof(tail) == f32)
    #assert(#typeof(explicit) == s64)
    #assert(#typeof(forwarded) == u16)
    Swag.require(value == 12_u16)
    Swag.require(first == 4_u8)
    Swag.require(tail == 4.5_f32)
    Swag.require(explicit == 21_s64)
    Swag.require(forwarded == 12_u16)
}

#test
{
    let typeShadowHolder:  MethodTypeShadowHolder!{u16}
    let constShadowHolder: MethodConstShadowHolder!{u16, 9}

    let value = typeShadowHolder.localUsesMethodType!{bool}(true)
    let count = constShadowHolder.localUsesMethodConst!{4}()

    #assert(#typeof(value) == bool)
    Swag.require(value == true)
    Swag.require(count == 4)
}
