#global #[Swag.StrictSafety]
#global private
using Core

// A view is behind many addresses that a value owns. No level is far enough to be forgotten, and two values of the same type stay apart.

struct Leaf
{
    items: Array!{u64}
}

struct Level0
{
    #[Swag.View]
    leaf: maybe *Leaf
}

struct Level1
{
    below: Array!{Level0}
}

struct Level2
{
    below: Array!{Level1}
}

struct Level3
{
    below: Array!{Level2}
}

struct Level4
{
    below: Array!{Level3}
}

struct Level5
{
    below: Array!{Level4}
}

struct Level6
{
    below: Array!{Level5}
}

struct Level7
{
    below: Array!{Level6}
}

func build(leaf: *Leaf)->Level7
    where result from leaf
{
    var level0 = Level0{leaf}
    var level1: Level1
    level1.below.add(#move level0)
    var level2: Level2
    level2.below.add(#move level1)
    var level3: Level3
    level3.below.add(#move level2)
    var level4: Level4
    level4.below.add(#move level3)
    var level5: Level5
    level5.below.add(#move level4)
    var level6: Level6
    level6.below.add(#move level5)
    var level7: Level7
    level7.below.add(#move level6)
    return #move level7
}

func put(top: *Level7, leaf: *Leaf)
    where top keeps leaf
    where ends top.below
{
    top.below.clear()
    discard leaf.items.count
}

func leafOf(top: *Level7)->maybe *Leaf
    where result from top
{
    if top.below.count == 0
    {
        return null
    }

    let at7 = ref top.below[0]
    if at7.below.count == 0
    {
        return null
    }

    let at6 = ref at7.below[0]
    if at6.below.count == 0
    {
        return null
    }

    let at5 = ref at6.below[0]
    if at5.below.count == 0
    {
        return null
    }

    let at4 = ref at5.below[0]
    if at4.below.count == 0
    {
        return null
    }

    let at3 = ref at4.below[0]
    if at3.below.count == 0
    {
        return null
    }

    let at2 = ref at3.below[0]
    if at2.below.count == 0
    {
        return null
    }

    let at1  = ref at2.below[0]
    let leaf = at1.leaf
    if not leaf
    {
        return null
    }

    return leaf
}

func returned()->Level7
{
    var leaf: Leaf
    return build(ref leaf)     // swc-expected-error {{strict_err_escaping_view}}
}

func readFromTheResult()->u64
{
    var gone: Leaf
    var top  = build(ref gone)
    let leaf = leafOf(ref top)
    if not leaf
    {
        return 0
    }

    let items = leaf.items.toSlice()
    gone.items.clear()
    return items.count     // swc-expected-error {{strict_err_ended_view}}
}

func keptByACall()->u64
{
    var gone: Leaf
    var top:  Level7
    put(ref top, ref gone)
    let leaf = leafOf(ref top)
    if not leaf
    {
        return 0
    }

    let items = leaf.items.toSlice()
    gone.items.clear()
    return items.count     // swc-expected-error {{strict_err_ended_view}}
}

func readByACall(gone: *Leaf)->u64
    where ends gone.items
{
    var top: Level7
    put(ref top, gone)
    let leaf = leafOf(ref top)
    if not leaf
    {
        return 0
    }

    let items = leaf.items.toSlice()
    gone.items.clear()
    return items.count     // swc-expected-error {{strict_err_ended_view}}
}

func notEnded()->u64
{
    var kept: Leaf
    var top  = build(ref kept)
    let leaf = leafOf(ref top)
    if not leaf
    {
        return 0
    }

    let items = leaf.items.toSlice()
    return items.count
}
