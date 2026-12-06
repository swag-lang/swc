#global private

interface IDynamicBorrowField {}
struct DynamicBorrowField { value: s32 }
impl IDynamicBorrowField for DynamicBorrowField {}

func returnDynamicInterfaceLocalField()->maybe *s32
{
    var local: DynamicBorrowField
    let view:  IDynamicBorrowField = ref local
    if view is DynamicBorrowField as value
    {
        return ref value.value     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

#[Swag.DynCast]
struct DynamicBorrowBase { value: s32 }
struct DynamicBorrowChild { using base: DynamicBorrowBase }

func returnDynamicLocal()->maybe *DynamicBorrowChild
{
    var value: DynamicBorrowChild
    return cast(maybe *DynamicBorrowChild, value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnAssumedDynamicLocal()->*DynamicBorrowChild
{
    var value: DynamicBorrowChild
    return assume cast (*DynamicBorrowChild, ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnDynamicBox(number: s32)->maybe *s32
{
    var value: any = number
    return (catch cast(maybe *s32, value) orelse null)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnDynamicParameter(value: *DynamicBorrowBase)->maybe *DynamicBorrowChild
{
    return (catch cast(maybe *DynamicBorrowChild, value) orelse null)
}

func returnRuntimeTargetView(target: typeinfo, source: any)->maybe any
{
    // The erased result may borrow an interface representation in this function's storage.
    // swc-expected-error@(+1) {{sanity_err_borrow_escape}}
    return (catch cast(maybe any, cast(target, source)) orelse null)
}
