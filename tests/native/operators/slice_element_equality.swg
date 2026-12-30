#global private

// Two slices give the answer their elements give. They used to compare raw bytes, so a slice and
// the array it views could disagree.

struct SliceCell
{
    value: s32
    tag:   s32
}

impl SliceCell
{
    mtd const opEquals(other: SliceCell)->bool => .value == other.value
}

struct SlicePadded
{
    small: u8
    wide:  u64
}

struct SliceNode
{
    name:     string
    children: [..] const SliceNode
}

struct SliceBox!{T}
{
    items: [..] const T
}

alias SliceLabel = string

#[Swag.Optimize(false)]
func same!{T}(a, b: [..] const T)->bool => a == b
#[Swag.Optimize(false)]
func differ!{T}(a, b: [..] const T)->bool => a != b

func sameOptimized!{T}(a, b: [..] const T)->bool => a == b

func check!{T}(a, b: [..] const T, expected: bool)
{
    Swag.require(same!{T}(a, b) == expected)
    Swag.require(differ!{T}(a, b) != expected)
    Swag.require(sameOptimized!{T}(a, b) == expected)
}

var g_cells: [2] [6] SliceCell
var g_text:  [2] [2] u8

// An element owning an 'opEquals' has it called, at each position.
#test
{
    for i in 6
    {
        g_cells[0][i] = SliceCell{cast(s32, i), 1}
        g_cells[1][i] = SliceCell{cast(s32, i), 2}
    }

    check!{SliceCell}(g_cells[0], g_cells[1], true)
    check!{SliceCell}(g_cells[0][0 to 2], g_cells[1][0 to 3], false)
    check!{SliceCell}(g_cells[0][0 until 0], g_cells[1][0 until 0], true)
    g_cells[1][5].value = 9
    check!{SliceCell}(g_cells[0], g_cells[1], false)
    check!{SliceCell}(g_cells[0][0 to 4], g_cells[1][0 to 4], true)
}

// Strings compare the text they view, whatever storage holds it.
#test
{
    g_text[0] = ['a', 'b']
    g_text[1] = ['a', 'b']
    let a: [2] string = [Swag.makeString(ref g_text[0][0], 2), "x"]
    let b: [2] string = [Swag.makeString(ref g_text[1][0], 2), "x"]
    check!{string}(a, b, true)
    check!{SliceLabel}(a, b, true)
    g_text[1][1] = 'c'
    check!{string}(a, b, false)
}

// Floats use numeric equality.
#test
{
    var a: [3] f32 = [0.0, 1, 2]
    var b: [3] f32 = [-0.0, 1, 2]
    check!{f32}(a, b, true)
    a[1] = Swag.F32.NaN
    check!{f32}(a, a, false)
}

// Padding is not a member.
#test
{
    var a, b: [2] SlicePadded
    Swag.memset(ref a, 0xFF, #sizeof(a))
    Swag.memset(ref b, 0x11, #sizeof(b))
    for i in 2
    {
        a[i].small = 1
        a[i].wide  = 2
        b[i].small = 1
        b[i].wide  = 2
    }

    check!{SlicePadded}(a, b, true)
    b[1].wide = 3
    check!{SlicePadded}(a, b, false)
}

// Slices of slices, of arrays and of tuples reach the elements in turn.
#test
{
    let a: [2] f32            = [0.0, 1]
    let b: [2] f32            = [-0.0, 1]
    let c: [1] [..] const f32 = [a]
    let d: [1] [..] const f32 = [b]
    check!{#type [..] const f32}(c, d, true)

    let e: [1] [2] f32 = [a]
    let f: [1] [2] f32 = [b]
    check!{#type [2] f32}(e, f, true)

    let g = ("k", SliceBox!{f32}{a})
    let h = ("k", SliceBox!{f32}{b})
    Swag.require(g == h)
}

// A type that views itself compares the whole tree.
#test
{
    func tree(leaf: [..] const SliceNode)->SliceNode => {"root", leaf}

    let a: [1] SliceNode = [{"leaf", []}]
    let b: [1] SliceNode = [{"leaf", []}]
    let c: [1] SliceNode = [{"other", []}]
    Swag.require(tree(a) == tree(b))
    Swag.require(tree(a) != tree(c))
}

// The compiler folds constant slices to the same answer.
#test
{
    const Zero:     [..] const f32 = [0.0, 1]
    const Negative: [..] const f32 = [-0.0, 1]
    const Other:    [..] const f32 = [0.0, 2]
    #assert(Zero == Negative)
    #assert(Zero != Other)
    Swag.require(Zero == Negative and Zero != Other)

    const Words: [..] const string = ["a", "b"]
    const Same:  [..] const string = ["a", "b"]
    const Less:  [..] const string = ["a", "c"]
    #assert(Words == Same)
    #assert(Words != Less)

    const Cells: [..] const SliceCell = [SliceCell{1, 2}]
    const Tags:  [..] const SliceCell = [SliceCell{1, 3}]
    Swag.require(Cells == Tags)
}
