#global private

struct ContextStaticVec2!{T}
{
    x: T
    y: T
}

impl ContextStaticVec2
{
    func make(x: T, y: T)->ContextStaticVec2
    {
        return {x: x, y: y}
    }

    mtd const doubled()->ContextStaticVec2
    {
        return ContextStaticVec2.make(me.x + me.x, me.y + me.y)
    }
}

alias ContextStaticAlias = ContextStaticVec2

struct ContextStaticBox!{T}
{
    value: ContextStaticVec2!{T}
}

impl ContextStaticBox
{
    mtd const expanded()->ContextStaticVec2
    {
        return ContextStaticVec2.make(me.value.x + 1, me.value.y + 1)
    }

    mtd const expandedViaAlias()->ContextStaticVec2
    {
        return ContextStaticAlias.make(me.value.x + 2, me.value.y + 2)
    }
}

func semaTest001()
{
    var v:   ContextStaticVec2!{s32} = {x: 3, y: 4}
    var box: ContextStaticBox!{s32}  = {value: {x: 10, y: 20}}
    let doubled                      = v.doubled()
    let expanded                     = box.expanded()
    let aliased                      = box.expandedViaAlias()

    #assert(#typeof(doubled) == ContextStaticVec2!{s32})
    #assert(#typeof(expanded) == ContextStaticVec2!{s32})
    #assert(#typeof(aliased) == ContextStaticVec2!{s32})
}
