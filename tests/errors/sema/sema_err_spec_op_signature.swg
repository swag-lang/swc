#global private

struct MissingConstUnaryMe
{
    value: s32
}

impl MissingConstUnaryMe
{
    mtd opUnary!{op: Swag.Operator}()->MissingConstUnaryMe { return {} }     // swc-expected-error {{sema_err_spec_op_signature}}
}

struct GenericMissingConstUnaryMe!{T}
{
    value: T
}

impl GenericMissingConstUnaryMe
{
    mtd opUnary!{op: Swag.Operator}()->GenericMissingConstUnaryMe!{T} { return {} }     // swc-expected-error {{sema_err_spec_op_signature}}
}

struct BadMultiIndexGet {}
struct BadMultiIndexSet {}
struct BadMultiIndexAssign {}
struct BadIndexPtrValueReturn {}
struct BadIndexPtrNullableReturn {}

impl BadMultiIndexGet
{
    mtd opIndex(row: s32, col: u32)->s32     // swc-expected-error {{sema_err_spec_op_signature}}
    {
        discard row, col
        return 0
    }
}

impl BadMultiIndexSet
{
    mtd opIndexSet(row: s32, col: u32, value: s32) { discard row, col, value }     // swc-expected-error {{sema_err_spec_op_signature}}
}

impl BadMultiIndexAssign
{
    mtd opIndexAssign!{op: Swag.Operator}(row: s32, col: u32, value: s32) {}     // swc-expected-error {{sema_err_spec_op_signature}}
}

// 'opIndexPtr' must hand back a non-null single-value pointer: the element's address.
impl BadIndexPtrValueReturn
{
    mtd opIndexPtr(index: u64)->s32     // swc-expected-error {{sema_err_spec_op_signature}}
    {
        discard index
        return 0
    }
}

impl BadIndexPtrNullableReturn
{
    mtd opIndexPtr(index: u64)->maybe *s32     // swc-expected-error {{sema_err_spec_op_signature}}
    {
        discard index
        return null
    }
}

#test
{
    var value  = MissingConstUnaryMe{value: 1}
    let result = -value
    #assert(#typeof(result) == MissingConstUnaryMe)
}

#test
{
    var value: GenericMissingConstUnaryMe!{s32} = {value: 1}
    let result = -value
    #assert(#typeof(result) == GenericMissingConstUnaryMe!{s32})
}

#test
{
    var get   = BadMultiIndexGet{}
    let value = get[0, 0]

    var set = BadMultiIndexSet{}
    set[0, 0] = value

    var assign = BadMultiIndexAssign{}
    assign[0, 0] += value
}
