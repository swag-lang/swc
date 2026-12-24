#global private

// 'return #move value' on a '#move' parameter transfers the caller's object: the parameter
// names it through a reference, so that object, not a temporary read from it, is reset to
// its defaults. The caller then drops an empty value and the result keeps the only owner.
//
// 'Wide' returns through the indirect (sret) path, 'Narrow' through a register.

var g_drops: s32

struct Wide
{
    id:  s32
    pad: [6] u64
}

impl Wide
{
    mtd opDrop()
    {
        if .id
        {
            g_drops += 1
        }
    }
}

struct Narrow
{
    id: s32
}

struct Holder
{
    value: Wide
    peer:  Narrow
}

impl Narrow
{
    mtd opDrop()
    {
        if .id
        {
            g_drops += 1
        }
    }
}

func passWide(value: #move Wide)->Wide
{
    return #move value
}

func passNarrow(value: #move Narrow)->Narrow
{
    return #move value
}

#[Swag.NoInline]
func passParenthesized(value: #move Wide)->Wide
{
    return (#move value)
}

#[Swag.Inline]
func passInline(value: #move Wide)->Wide
{
    return #move value
}

func passFallible(value: #move Wide, ok: bool)->Wide fail
{
    if not ok
    {
        fail 3
    }

    return #move value
}

func forwardFallible(ok: bool)->Wide fail
{
    var node: Wide
    node.id = 5
    let result = try passFallible(#move node, ok)
    return result
}

#test
{
    g_drops = 0
    scope
    {
        var source = Wide{id: 1}
        let result = passWide(#move source)
        Swag.require(result.id == 1)
        Swag.require(source.id == 0)
    }
    Swag.require(g_drops == 1)
}

#test
{
    g_drops = 0
    scope
    {
        var source = Wide{id: 6}
        let result = passParenthesized(#move source)
        Swag.require(result.id == 6)
        Swag.require(source.id == 0)
    }
    Swag.require(g_drops == 1)
}

#test
{
    g_drops = 0
    scope
    {
        var source: Holder
        source.value.id = 4
        source.peer.id  = 5
        let result = passWide(#move source.value)
        Swag.require(result.id == 4)
        Swag.require(source.value.id == 0)
        Swag.require(source.peer.id == 5)
    }
    Swag.require(g_drops == 2)
}

#test
{
    g_drops = 0
    scope
    {
        var source = Narrow{id: 2}
        let result = passNarrow(#move source)
        Swag.require(result.id == 2)
        Swag.require(source.id == 0)
    }
    Swag.require(g_drops == 1)
}

#test
{
    g_drops = 0
    scope
    {
        var source = Wide{id: 3}
        let result = passInline(#move source)
        Swag.require(result.id == 3)
        Swag.require(source.id == 0)
    }
    Swag.require(g_drops == 1)
}

#test
{
    g_drops = 0
    scope
    {
        let result = catch forwardFallible(true) orelse Wide{}
        Swag.require(result.id == 5)
        Swag.require(g_drops == 0)
    }
    Swag.require(g_drops == 1)

    g_drops = 0
    let failed = catch forwardFallible(false) orelse Wide{}
    Swag.require(failed.id == 0)
    Swag.require(g_drops == 1)
}
