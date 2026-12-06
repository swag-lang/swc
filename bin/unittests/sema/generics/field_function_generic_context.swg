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

func functionLocalImplicitBox!{T}()->bool
{
    struct Local
    {
        item: Box
    }

    var data: Local
    return #typeof(data.item.value) == T
}

func functionLocalImplicitBuffer!{T, N: s32}()->bool
{
    struct Local
    {
        item: Buffer
    }

    var data: Local
    return #typeof(data.item.values) == #type [N] T
}

func functionLocalPartialBox!{T, V}()->bool
{
    struct Local
    {
        item: MiddleDefaultBox!{T}
    }

    var data: Local
    return #typeof(data.item.first) == T and
           #typeof(data.item.second) == string and
           #typeof(data.item.third) == V
}

func functionLocalExplicitPrefixValue!{T}()->bool
{
    struct Local
    {
        item: PrefixDefaultBuffer!{3}
    }

    var data: Local
    return #typeof(data.item.values) == #type [3] T
}

func functionLocalImplicitRenamedBox!{U}()->bool
{
    struct Local
    {
        item: Box
    }

    var data: Local
    return #typeof(data.item.value) == U
}

func functionLocalImplicitRenamedBuffer!{U, M: s32}()->bool
{
    struct Local
    {
        item: Buffer
    }

    var data: Local
    return #typeof(data.item.values) == #type [M] U
}

func functionLocalRenamedPartialBox!{A, B}()->bool
{
    struct Local
    {
        item: MiddleDefaultBox!{A}
    }

    var data: Local
    return #typeof(data.item.first) == A and
           #typeof(data.item.second) == string and
           #typeof(data.item.third) == B
}

func functionLocalRenamedExplicitPrefixValue!{U}()->bool
{
    struct Local
    {
        item: PrefixDefaultBuffer!{3}
    }

    var data: Local
    return #typeof(data.item.values) == #type [3] U
}

func functionReturnOnlyFactory!{T}(value: s32)->T
{
    return cast(T, value)
}

func functionReturnOnlyForward!{T}(value: s32)->bool
{
    let result = functionReturnOnlyFactory(value)
    return #typeof(result) == T
}

struct MethodTypeShadowHolder!{T} {}

impl MethodTypeShadowHolder
{
    func localUsesMethodType!{T}(value: T)->bool
    {
        struct Local
        {
            item: Box
        }

        var data: Local
        return #typeof(data.item.value) == T and #typeof(value) == T
    }
}

struct MethodConstShadowHolder!{T, N: s32} {}

impl MethodConstShadowHolder
{
    func localUsesMethodConst!{N: s32}(const me)->bool
    {
        struct Local
        {
            item: Buffer
        }

        var data: Local
        return #typeof(data.item.values) == #type [N] T
    }
}

func semaTest001()
{
    let typeShadowHolder:  MethodTypeShadowHolder!{u16}
    let constShadowHolder: MethodConstShadowHolder!{u16, 9}

    #assert(functionLocalImplicitBox!{u16}())
    #assert(functionLocalImplicitBuffer!{u8, 4}())
    #assert(functionLocalPartialBox!{bool, f32}())
    #assert(functionLocalExplicitPrefixValue!{s64}())
    #assert(functionLocalImplicitRenamedBox!{u16}())
    #assert(functionLocalImplicitRenamedBuffer!{u8, 4}())
    #assert(functionLocalRenamedPartialBox!{bool, f32}())
    #assert(functionLocalRenamedExplicitPrefixValue!{s64}())
    #assert(functionReturnOnlyForward!{u16}(12))
    #assert(typeShadowHolder.localUsesMethodType!{bool}(true))
    #assert(constShadowHolder.localUsesMethodConst!{4}())
}
