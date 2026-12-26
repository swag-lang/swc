#global #[Swag.StrictSafety]
#global private
using Core

// A new object can go in front of what a field shows. The field then leads to the same things by one more object, and the callers have nothing to know.
// It is another matter when the new object shows what another field leads to, or what is behind an object that the field had.

struct Item
{
    value: s32
    name:  String
}

struct Node
{
    #[Swag.View]
    prev: maybe *Node
    #[Swag.View]
    item: maybe *Item
    #[Swag.View]
    other: maybe *Node
}

// Right: 'prev' leads to what it led to.
internal func pushes(node: *Node)
{
    let one = Memory.new!{Node}()
    one.prev  = node.prev
    node.prev = one
}

// Wrong: what 'prev' leads to was behind another object, which the callers know.
internal func skips(node: *Node)
{
    let prev = node.prev
    if prev
    {
        node.prev = prev.prev     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func skipsByNew(node: *Node)
{
    let prev = node.prev
    if prev
    {
        let one = Memory.new!{Node}()
        one.prev  = prev.prev
        node.prev = one     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func skipsByEither(node: *Node, isNew: bool)
{
    let prev = node.prev
    if prev
    {
        var one = isNew ? Memory.new!{Node}() : prev
        one.prev  = prev.prev     // swc-expected-error {{strict_err_missing_clause}}
        node.prev = one           // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func fromOther(node: *Node)
{
    let one = Memory.new!{Node}()
    one.prev  = node.other
    node.prev = one     // swc-expected-error {{strict_err_missing_clause}}
}

internal func takesItem(node: *Node)
{
    let one = Memory.new!{Node}()
    one.item  = node.item
    node.prev = one     // swc-expected-error {{strict_err_missing_clause}}
}

internal func pushesTwo(node: *Node)
{
    let one = Memory.new!{Node}()
    let two = Memory.new!{Node}()
    one.prev  = node.prev
    two.prev  = one
    node.prev = two
}

internal func pushesBoth(node: *Node)
{
    let one = Memory.new!{Node}()
    one.prev  = node.prev
    one.other = node.other
    node.prev = one     // swc-expected-error {{strict_err_missing_clause}}
}

private func push(node: *Node)
{
    let one = Memory.new!{Node}()
    one.prev  = node.prev
    node.prev = one
}

func readsPushed()->s32
{
    var node: Node
    var item: Item
    if true
    {
        var last: Node
        last.item = ref item
        node.prev = ref last
        push(ref node)
    }

    let prev = node.prev     // swc-expected-error {{strict_err_ended_view}}
    let far  = prev ? prev.prev : null
    return far != null and far.item != null ? 1 : 0
}

// Strict code of the module calls these functions. Nobody would know what is behind these fields otherwise, and no clause would be missing.
func asks(node: *Node)
{
    pushes(node)
    skips(node)
    skipsByNew(node)
    skipsByEither(node, true)
    fromOther(node)
    takesItem(node)
    pushesTwo(node)
    pushesBoth(node)
}
