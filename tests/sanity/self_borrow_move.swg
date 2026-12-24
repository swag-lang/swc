#global private

struct SelfBorrowMove
{
    values: [4] s32
    cursor: maybe *s32
}

func readMovedSelfBorrow()->s32
{
    var source = SelfBorrowMove{}
    source.cursor = ref source.values[0]
    var target = #move source
    return deref unwrap target.cursor     // swc-expected-error {{sanity_err_use_after_move}}
}

struct PackedSelfBorrowMove
{
    first, second: s32
    cursor:        maybe *s32
}

func readPackedMovedSelfBorrow()->s32
{
    var source = PackedSelfBorrowMove{}
    source.cursor = ref source.first
    var target = #move source
    return deref unwrap target.cursor     // swc-expected-error {{sanity_err_use_after_move}}
}

struct FirstFieldSelfBorrowMove
{
    cursor: maybe *s32
    value:  s32
}

func readFirstFieldMovedSelfBorrow()->s32
{
    var source = FirstFieldSelfBorrowMove{}
    source.cursor = ref source.value
    var target = #move source
    return deref unwrap target.cursor     // swc-expected-error {{sanity_err_use_after_move}}
}

#test
{
    discard readMovedSelfBorrow()
    discard readPackedMovedSelfBorrow()
    discard readFirstFieldMovedSelfBorrow()
}

// Copies keep borrowing live source storage. Replacing a copied pointer makes it
// independent of that source before the source is moved.
#test
{
    var source = SelfBorrowMove{}
    source.values[0] = 7
    source.cursor    = ref source.values[0]
    var copied = source
    Swag.require(deref unwrap copied.cursor == 7)

    var independent: s32 = 11
    copied.cursor = ref independent
    var target = #move source
    Swag.require(deref copied.cursor == 11)
    target.cursor = ref target.values[0]
    Swag.require(deref target.cursor == 7)
}

struct RepairedSelfBorrowMove
{
    value:  s32
    cursor: maybe *s32
}

impl RepairedSelfBorrowMove
{
    mtd opPostMove()
    {
        .cursor = ref .value
    }
}

// A post-move hook can repair an internal pointer in its new storage.
#test
{
    var source = RepairedSelfBorrowMove{value: 13}
    source.cursor = ref source.value
    var target = #move source
    Swag.require(deref unwrap target.cursor == 13)
    deref target.cursor = 17
    Swag.require(target.value == 17)
}
