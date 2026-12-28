#global #[Swag.StrictSafety]
#global public
using Core

// Two parts of one object are apart, and so is what each of them owns: storage has one owner. A view follows its storage when this one moves.

struct Leaf
{
    bytes: Array!{u8}
    id:    u32
}

struct Tree
{
    left, right: Array!{Leaf}
}

func addTo(list: *Array!{Leaf}, leaf: *const Leaf)->u32
    where ends list
    where list apart from leaf
{
    let id = ref leaf.id
    list.clear()
    return deref id
}

// A parameter can have the name of the first word of another clause.
func copyInto(result: *Array!{u8}, leaf: *const Leaf)
    where ends result
    where result apart from leaf
{
    result.clear()
    result.add(cast(u8, leaf.id & 0xFF))
}

func otherList(tree: *Tree)->u32
    where ends tree.left => addTo(ref tree.left, ref tree.right[0])

func otherBytes(tree: *Tree)
    where ends tree.left.buffer.bytes
{
    copyInto(ref tree.left[0].bytes, ref tree.right[0])
}

func sameList(tree: *Tree)->u32
    where ends tree.left
{
    return addTo(ref tree.left, ref tree.left[0])     // swc-expected-error {{strict_err_shared_argument}}
}

func sameLeaf(tree: *Tree)
    where ends tree.left.buffer.bytes
{
    copyInto(ref tree.left[0].bytes, ref tree.left[0])     // swc-expected-error {{strict_err_shared_argument}}
}

func afterMove(tree: *Tree)->u32
    where ends tree.left
    where ends tree.right
{
    let leaf = ref tree.left[0]
    tree.right = #move tree.left
    return addTo(ref tree.right, leaf)     // swc-expected-error {{strict_err_ended_view}}
}

func afterSwap(tree: *Tree)->u32
    where ends tree.left
    where ends tree.right
{
    let leaf = ref tree.left[0]
    let old = #move tree.left
    tree.left = #move tree.right
    tree.right = #move old
    return addTo(ref tree.right, leaf)     // swc-expected-error {{strict_err_ended_view}}
}

func eitherList(tree: *Tree, isLeft: bool)->u32
    where ends tree.left
{
    let leaf = isLeft ? ref tree.left[0] : ref tree.right[0]
    return addTo(ref tree.left, leaf)     // swc-expected-error {{strict_err_shared_argument}}
}

func laterList(tree: *Tree)->u32
    where ends tree.left
{
    var leaf = ref tree.right[0]
    for _ in 2
    {
        leaf = ref tree.left[0]
    }

    return addTo(ref tree.left, leaf)     // swc-expected-error {{strict_err_shared_argument}}
}

// Several trees: the caller proves nothing of the two that it receives.
func twoTrees(first: *Tree, second: *const Tree)->u32
    where ends first.left
{
    return addTo(ref first.left, ref second.right[0])     // swc-expected-error {{strict_err_shared_argument}}
}

func twoTreesApart(first: *Tree, second: *const Tree)->u32
    where ends first.left
    where first.left apart from second
{
    return addTo(ref first.left, ref second.right[0])
}
