#global private

// Self-borrows need no annotation. They are valid locally, but copying the
// carrier out of the frame does not relocate the storage its fields address.
struct SelfStorage
{
    values: [4] s32
    cursor: maybe *s32
}

func returnSelfStorage()->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    return source     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnSelfStoragePointer()->maybe *s32
{
    var source = SelfStorage{}
    source.cursor = ref source.values[1]
    return source.cursor     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnCopiedSelfStorage()->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[2]
    let copy = source
    return copy     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnCopiedSelfStorageField()->maybe *s32
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    let copy = source
    return copy.cursor     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnSelfAssignedStorage()->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    source        = source
    return source     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnReboundSelfStorage(pointer: *s32)->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    source.cursor = pointer
    return source
}

struct SelfSlice
{
    values: [4] s32
    view:   [..] s32
}

func returnSelfSlice()->SelfSlice
{
    var source: SelfSlice
    source.values = [0, 0, 0, 0]
    source.view   = source.values
    return source     // swc-expected-error {{sanity_err_borrow_escape}}
}

struct NestedSelfStorage
{
    item: SelfStorage
}

func returnNestedSelfStorage()->NestedSelfStorage
{
    var source = NestedSelfStorage{}
    source.item.cursor = ref source.item.values[0]
    return source     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnClearedSelfStorage()->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    source.cursor = null
    return source
}

func returnConditionallyClearedSelfStorage(clear: bool)->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    if clear
    {
        source.cursor = null
    }
    return source     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnFullyReboundSelfStorage(pointer: *s32, clear: bool)->SelfStorage
{
    var source = SelfStorage{}
    source.cursor = ref source.values[0]
    if clear
    {
        source.cursor = null
    }
    else
    {
        source.cursor = pointer
    }
    return source
}

#test
{
    var source = SelfStorage{}
    source.cursor       = ref source.values[0]
    deref source.cursor = 7
    let copy = source
    Swag.require(source.values[0] == 7)
    Swag.require(deref unwrap copy.cursor == 7)

    var external = 9
    let rebound  = returnReboundSelfStorage(ref external)
    Swag.require(deref unwrap rebound.cursor == 9)
    Swag.require(returnClearedSelfStorage().cursor == null)
    Swag.require(returnFullyReboundSelfStorage(ref external, true).cursor == null)
    let branchRebound = returnFullyReboundSelfStorage(ref external, false)
    Swag.require(deref unwrap branchRebound.cursor == 9)
}
