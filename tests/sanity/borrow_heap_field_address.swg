#global private

struct HeapFieldAddressEntry
{
    value: s32
}

struct HeapFieldAddressTable
{
    entries: maybe [*] HeapFieldAddressEntry
}

impl HeapFieldAddressTable
{
    #[Swag.NoInline]
    mtd valueAddr()->*s32
    {
        let slots = unwrap .entries
        return ref slots[0].value
    }
}

var heapFieldAddressSaved: maybe *s32

#test
{
    var request: Swag.AllocatorRequest
    request.size = #sizeof(HeapFieldAddressEntry)
    let allocator = unwrap Swag.getContext().allocator
    allocator.alloc(ref request)
    defer allocator.free(ref request)

    var table: HeapFieldAddressTable
    table.entries          = cast([*] HeapFieldAddressEntry, unwrap request.address)
    table.entries[0].value = 41
    heapFieldAddressSaved  = table.valueAddr()
    Swag.require(deref unwrap heapFieldAddressSaved == 41)
    heapFieldAddressSaved = null
}

// The same projection must keep the borrow when the stored pointer names a local.
func heapFieldAddressRejectLocal()
{
    var entry: HeapFieldAddressEntry
    var table: HeapFieldAddressTable
    table.entries         = cast([*] HeapFieldAddressEntry, ref entry)
    heapFieldAddressSaved = table.valueAddr()     // swc-expected-error {{sanity_err_borrow_escape}}
}
