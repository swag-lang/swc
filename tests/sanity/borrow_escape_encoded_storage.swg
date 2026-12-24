#global private

struct Holder { target: maybe *u64 }

func storeThroughEncodedPointer(holder: *Holder)
{
    let bits  = cast(u64, holder)
    var local = 7_u64
    cast(*Holder, bits).target = ref local     // swc-expected-error {{sanity_err_borrow_escape}}
}

// An immediate round trip still points into storage owned by this frame.
func localEncodedStorage()->u64
{
    var local   = 7_u64
    var holder: Holder
    let pointer = ref holder
    cast(*Holder, cast(u64, pointer)).target = ref local
    return deref unwrap holder.target
}

// Pointer qualifier conversions preserve ordinary field-sensitive tracking.
func localTypedStorage()->u64
{
    var local   = 11_u64
    var holder: Holder
    let pointer = ref holder
    cast(*Holder, pointer).target = ref local
    return deref unwrap holder.target
}
