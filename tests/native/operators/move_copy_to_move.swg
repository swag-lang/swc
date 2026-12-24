#global private

// A '#move' parameter accepts a plain (copyable) value: the caller materializes a
// temporary deep copy at the call site and passes it as the move reference. The
// temporary is dropped right after the call, which is a no-op when the callee
// consumed it.

var g_copies: s32
var g_moves:  s32
var g_drops:  s32

struct Tracked
{
    x: s32
}

impl Tracked
{
    mtd opPostCopy() { g_copies += 1 }
    mtd opPostMove() { g_moves += 1 }
    mtd opDrop()
    {
        if .x != 0
        {
            g_drops += 1
        }
    }
}

var g_slot: Tracked

func sink(v: #move Tracked)
{
    g_slot = #nodrop #move v
}

// A sink that does NOT always consume its parameter.
func sinkIf(cond: bool, v: #move Tracked)
{
    if cond
    {
        g_slot = #nodrop #move v
    }
}

// Copy call style: implicit temporary copy, source untouched.
#test
{
    g_copies, g_moves, g_drops = 0
    var a = Tracked{1}
    sink(a)
    Swag.require(g_slot.x == 1)
    Swag.require(a.x == 1)
    Swag.require(g_copies == 1)
    Swag.require(g_moves == 1)
    Swag.require(g_drops == 0)     // temp consumed: drop is a no-op
}

// Move call style: unchanged, zero cost.
#test
{
    g_copies, g_moves, g_drops = 0
    var b = Tracked{2}
    sink(#move b)
    Swag.require(g_slot.x == 2)
    Swag.require(g_copies == 0)
    Swag.require(g_moves == 1)
}

// Callee does not consume: the live temporary is dropped by the caller.
#test
{
    g_copies, g_moves, g_drops = 0
    var c = Tracked{3}
    sinkIf(false, c)
    Swag.require(g_copies == 1)
    Swag.require(g_moves == 0)
    Swag.require(g_drops == 1)
    Swag.require(c.x == 3)
}

// Loop: each iteration has its own temporary lifetime.
#test
{
    g_copies, g_moves, g_drops = 0
    var d = Tracked{4}
    for var i = 0; i < 4; i += 1
    {
        sinkIf((i & 1) == 0, d)
    }
    Swag.require(g_copies == 4)
    Swag.require(g_moves == 2)
    Swag.require(g_drops == 2)
}

// Through a function value: one signature, both call styles.
#test
{
    g_copies, g_moves, g_drops = 0
    let f: func(v: #move Tracked) = ref sink
    var e = Tracked{5}
    f(e)
    Swag.require(g_slot.x == 5)
    Swag.require(g_copies == 1)
    Swag.require(g_moves == 1)

    var h = Tracked{6}
    f(#move h)
    Swag.require(g_slot.x == 6)
    Swag.require(g_moves == 2)
}

// The '#fwd' copy variant (exact match) wins over copy-to-move on the move variant.
func storeFwd(v: #fwd Tracked)
{
    g_slot = #nodrop #fwd v
}

#test
{
    g_copies, g_moves, g_drops = 0
    var a = Tracked{7}
    storeFwd(a)
    Swag.require(g_slot.x == 7)
    Swag.require(g_copies == 1)
    Swag.require(g_moves == 0)     // no temporary: the dedicated copy variant was selected
}

// Non-copyable types keep working through an explicit '#move'.
#[Swag.NoCopy]
struct MoveOnly
{
    x: s32
}

impl MoveOnly
{
    mtd opDrop() {}
    mtd opPostMove() {}
}

var g_moveOnly: MoveOnly

func sinkMoveOnly(v: #move MoveOnly)
{
    g_moveOnly = #nodrop #move v
}

#test
{
    var m = MoveOnly{8}
    sinkMoveOnly(#move m)
    Swag.require(g_moveOnly.x == 8)
}

// Copy-to-move also works for scalar types: a plain scalar variable binds a
// '#move' scalar parameter through a call-site temporary.
var g_scalar: s32

func sinkScalar(v: #move s32)
{
    g_scalar = v
}

#test
{
    g_scalar = 0
    var n = 42
    sinkScalar(n)
    Swag.require(g_scalar == 42)
    Swag.require(n == 42)     // source untouched

    var p = 43
    sinkScalar(#move p)
    Swag.require(g_scalar == 43)
}

// An untyped literal also binds a '#move' scalar parameter: it is materialized into
// the call-site temporary like a plain variable.
#test
{
    g_scalar = 0
    sinkScalar(7)
    Swag.require(g_scalar == 7)
    sinkScalar(40 + 5)
    Swag.require(g_scalar == 45)
}

// An explicit '#move' argument to a BY-VALUE parameter moves the source into a
// call-site temporary that the callee borrows: the caller drops the temporary right
// after the call, and the source is consumed.
func plainSink(v: Tracked)
{
    g_slot = #nodrop v
}

#test
{
    g_copies, g_moves, g_drops = 0
    var a = Tracked{9}
    plainSink(#move a)
    Swag.require(g_slot.x == 9)
    Swag.require(g_moves == 1)      // move into the temporary
    Swag.require(g_copies == 1)     // the callee copies the borrowed temporary
    Swag.require(g_drops == 1)      // the caller drops the temporary
    Swag.require(a.x == 0)          // source consumed (reset to defaults)
}

// On a by-value scalar parameter, '#move' is accepted and equivalent to a plain pass.
func plainScalarSink(v: s32)
{
    g_scalar = v
}

#test
{
    g_scalar = 0
    var n = 51
    plainScalarSink(#move n)
    Swag.require(g_scalar == 51)
}

enum Color { Red, Green, Blue }

var g_color: Color = .Red

func sinkColor(v: #move Color)
{
    g_color = v
}

#test
{
    var c = Color.Blue
    sinkColor(c)
    Swag.require(g_color == .Blue)
    sinkColor(#move c)
    Swag.require(g_color == .Blue)
}
