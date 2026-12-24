#global private

struct IndirectContentsValue
{
    pointer: maybe *s32
    count:   u64
}

var indirectContentsGlobal = 31
var indirectContentsGlobalCarrier: IndirectContentsValue
var indirectContentsSaved:         IndirectContentsValue
var indirectContentsSavedSlot:     maybe *IndirectContentsValue

#[Swag.NoInline]
func indirectContentsCopy(destination: *IndirectContentsValue, source: *IndirectContentsValue)
{
    deref destination = deref source
}

#[Swag.NoInline]
func indirectContentsByValue(destination: *IndirectContentsValue, value: IndirectContentsValue)
{
    indirectContentsCopy(destination, ref value)
}

#[Swag.NoInline]
func indirectContentsRead(source: *IndirectContentsValue)->IndirectContentsValue => deref source

#[Swag.NoInline]
func indirectContentsIdentity(source: *IndirectContentsValue)->*IndirectContentsValue => source

#[Swag.NoInline]
func indirectContentsKeepValue(value: IndirectContentsValue)
{
    indirectContentsSaved = value
}

#[Swag.NoInline]
func indirectContentsKeepSlot(source: *IndirectContentsValue)
{
    indirectContentsSavedSlot = source
}

// The intermediate parameter slot dies, while the copied field still names a global.
#test
{
    indirectContentsGlobalCarrier = IndirectContentsValue{pointer: ref indirectContentsGlobal, count: 2}
    var value = IndirectContentsValue{pointer: ref indirectContentsGlobal, count: 1}
    indirectContentsByValue(ref indirectContentsSaved, value)
    Swag.require(indirectContentsSaved.pointer == ref indirectContentsGlobal)
    Swag.require(indirectContentsSaved.count == 1)
    let copied = indirectContentsRead(ref value)
    Swag.require(copied.pointer == ref indirectContentsGlobal)
    var destination: IndirectContentsValue
    indirectContentsCopy(ref destination, ref indirectContentsGlobalCarrier)
    Swag.require(destination.pointer == ref indirectContentsGlobal)
    Swag.require(destination.count == 2)
}

// These unsafe paths are definitions only. Copying contents must preserve their lifetime.
func indirectContentsRejectPointee()
{
    var local = 7
    var value = IndirectContentsValue{pointer: ref local, count: 1}
    indirectContentsByValue(ref indirectContentsSaved, value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func indirectContentsRejectParameterSlot(value: IndirectContentsValue)
{
    indirectContentsKeepSlot(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func indirectContentsRejectReturnedCopy()->IndirectContentsValue
{
    var local = 7
    var value = IndirectContentsValue{pointer: ref local, count: 1}
    let copy  = indirectContentsRead(ref value)
    return copy     // swc-expected-error {{sanity_err_borrow_escape}}
}

func indirectContentsRejectNestedCopy()
{
    var local = 7
    var value = IndirectContentsValue{pointer: ref local, count: 1}
    indirectContentsKeepValue(indirectContentsRead(ref value))     // swc-expected-error {{sanity_err_borrow_escape}}
}

// Opaque pointer results retain a conservative input-lifetime bound: a may-alias
// return bit does not prove that every returned object is exactly the input slot.
func indirectContentsRejectNestedPointer()
{
    var local = 7
    var value = IndirectContentsValue{pointer: ref local, count: 1}
    indirectContentsCopy(ref indirectContentsSaved, indirectContentsIdentity(ref value))     // swc-expected-error {{sanity_err_borrow_escape}}
}

func indirectContentsRejectPointerSnapshot()
{
    var local   = 7
    var value   = IndirectContentsValue{pointer: ref local, count: 1}
    let pointer = indirectContentsIdentity(ref value)
    indirectContentsCopy(ref indirectContentsSaved, pointer)     // swc-expected-error {{sanity_err_borrow_escape}}
}
