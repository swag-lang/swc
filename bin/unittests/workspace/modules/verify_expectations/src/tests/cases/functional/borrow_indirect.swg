#global if #command == Swag.CompilerCommand.Test
#global private

using StaticApi

func fillImportedIndirectValue(destination: *DepBorrowIndirectValue)
{
    var source = DepBorrowIndirectValue{depBorrowIndirectGlobal()}
    depBorrowIndirectCopy(destination, ref source)
}

func returnImportedIndirectValue()->DepBorrowIndirectValue
{
    var source = DepBorrowIndirectValue{depBorrowIndirectGlobal()}
    return depBorrowIndirectRead(ref source)
}

// Copying a scalar does not retain the local source slot.
#test
{
    var destination = 0
    scope
    {
        var source = 42
        depBorrowIndirectCopyScalar(ref destination, ref source)
    }
    Swag.require(destination == 42)
}

// A copied pointer field keeps its own lifetime, independent of the local carrier.
#test
{
    var destination: DepBorrowIndirectValue
    fillImportedIndirectValue(ref destination)
    Swag.require(deref unwrap destination.item == 37)
    let returned = returnImportedIndirectValue()
    Swag.require(deref unwrap returned.item == 37)
}

#test
{
    scope
    {
        var source = DepBorrowIndirectValue{depBorrowIndirectGlobal()}
        depBorrowIndirectStore(ref source)
    }
    Swag.require(depBorrowIndirectStoredValue() == 37)
}

func rejectImportedIndirectCopy(destination: *DepBorrowIndirectValue)
{
    var local  = 7
    var source = DepBorrowIndirectValue{ref local}
    depBorrowIndirectCopy(destination, ref source)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func rejectImportedIndirectReturn()->DepBorrowIndirectValue
{
    var local  = 7
    var source = DepBorrowIndirectValue{ref local}
    return depBorrowIndirectRead(ref source)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func rejectImportedIndirectStore()
{
    var local  = 7
    var source = DepBorrowIndirectValue{ref local}
    depBorrowIndirectStore(ref source)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func rejectImportedDirectAddress()
{
    var source = DepBorrowIndirectValue{depBorrowIndirectGlobal()}
    depBorrowIndirectKeepAddress(ref source)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func rejectImportedLegacyDirectMask(destination: *DepBorrowIndirectValue)
{
    var source = DepBorrowIndirectValue{depBorrowIndirectGlobal()}
    depBorrowIndirectLegacyCopy(destination, ref source)     // swc-expected-error {{sanity_err_borrow_escape}}
}
