#global private

struct ShadowItem
{
    count: s32
}

struct SetterItem
{
    count: s32
}

impl SetterItem
{
    mtd opSet(value: s32)
    {
        .count = value
    }
}

struct GenericSetterItem!{T}
{
    count: u64
}

impl GenericSetterItem
{
    mtd opSet(values: [..] const T)
    {
        me.count = values.count
    }
}

func set()->ShadowItem { return {count: -1} }
func set(value: s32)->s32 { return value }
func set!{T}(value: T)->T { return value }
func makeShadowItem(value: s32)->ShadowItem { return {count: value} }

#test
{
    let set: ShadowItem = ShadowItem{count: 3}
    Swag.require(set.count == 3)
}

#test
{
    let set: ShadowItem = makeShadowItem(4)
    Swag.require(set.count == 4)
}

func readShadow(set: ShadowItem)->s32
{
    return set.count
}

#test
{
    Swag.require(readShadow({count: 5}) == 5)
}

#test
{
    scope
    {
        let set: ShadowItem = ShadowItem{count: 6}
        Swag.require(set.count == 6)
    }
}

#test
{
    let set: ShadowItem = makeShadowItem(7)
    Swag.require(set.count == 7)
}

#test
{
    let set: SetterItem = 8
    Swag.require(set.count == 8)
}

#test
{
    let values = [1, 2, 3]
    let set: GenericSetterItem!{s32} = values[to]
    Swag.require(set.count == 3)
}
