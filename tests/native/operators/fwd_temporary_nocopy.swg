#global private

// A temporary nobody else owns binds a '#fwd' or '#move' parameter of a non-copyable type: it is
// handed over without a copy, whether the type is marked '#[Swag.NoCopy]' or only holds a field
// that is. A callee that consumes it leaves nothing to drop; one that borrows it leaves the call
// site to drop it once.

var g_drops: s32

#[Swag.NoCopy]
struct Leaf
{
    x: s32
}

impl Leaf
{
    mtd opPostMove() {}

    mtd opDrop()
    {
        if .x
        {
            g_drops += 1
        }
    }
}

struct Holder
{
    value: s32
    leaf:  Leaf
}

var g_leaves: [4] Leaf
var g_count:  u32

func keepLeaf(value: #fwd Leaf)
{
    g_leaves[g_count] = #nodrop #fwd value
    g_count += 1
}

func takeLeaf(value: #move Leaf)
{
    g_leaves[g_count] = #nodrop #move value
    g_count += 1
}

#[Swag.NoInline]
func makeLeaf(x: s32)->Leaf => {x}

func sumHolder(value: #fwd Holder)->s32 => value.value + value.leaf.x

#test
{
    keepLeaf(Leaf{1})
    keepLeaf(makeLeaf(2))
    takeLeaf(Leaf{3})
    takeLeaf({4})
    Swag.assert(g_count == 4)
    Swag.assert(g_drops == 0)
    for index in 4
    {
        Swag.assert(g_leaves[index].x == cast(s32, index) + 1)
    }

    let sum = sumHolder(Holder{5, {6}})
    Swag.require(sum == 11)
    Swag.assert(g_drops == 1)
}
