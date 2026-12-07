#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// 'Core.List' owns its chain through its head. A node handed back by the list is part of
// that chain: emptying the list invalidates it, and removing it releases it. A pointer to
// another node survives both an insertion and the removal of a different node, which the
// list's own tests exercise.
#[Swag.Sanity(.Lifecycle, true)]
func listReadsNodeAfterClear()->s32
{
    var list: List!{s32}
    let node = list.addBack(4)     // swc-expected-note {{sema_note_borrow_taken_here}}
    list.clear()                   // swc-expected-error {{sanity_err_borrow_invalidated}}
    return node.value              // swc-expected-note {{sema_note_borrow_read_here}}
}

#[Swag.Sanity(.Lifecycle, true)]
func listReadsFrontNodeAfterClear()->s32
{
    var list: List!{s32}
    let node = list.addFront(4)     // swc-expected-note {{sema_note_borrow_taken_here}}
    list.clear()                    // swc-expected-error {{sanity_err_borrow_invalidated}}
    return node.value               // swc-expected-note {{sema_note_borrow_read_here}}
}

#[Swag.Sanity(.Lifecycle | .Memory, true)]
#test
{
    var list: List!{s32}
    let node = list.addBack(1)
    list.addBack(2)
    list.remove(node)                  // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(node.value == 1)      // swc-expected-error {{sanity_err_use_after_free}}
}
