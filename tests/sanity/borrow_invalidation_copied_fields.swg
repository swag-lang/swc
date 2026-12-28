#global private
using Swag

// Field-only writes preserve borrowed slots, while relocating entries invalidates them.
// Opaque accessors must preserve that distinction.

struct BorrowFieldEntry { value: maybe *s32, marker: s32 }
struct BorrowFieldCache
{
    data:     maybe [*] BorrowFieldEntry
    capacity: u64
}
impl BorrowFieldCache
{
    mtd opDrop()
    {
        if .data
        {
            var request: AllocatorRequest
            request.address = .data
            request.size    = .capacity * #sizeof(BorrowFieldEntry)
            Swag.getContext().allocator!.free(ref request)
        }
    }

    #[Swag.NoInline]
    mtd reserve(count: u64)
    {
        var request: AllocatorRequest
        request.address = .data
        request.oldSize = .capacity * #sizeof(BorrowFieldEntry)
        request.size    = count * #sizeof(BorrowFieldEntry)
        Swag.getContext().allocator!.realloc(ref request)
        .data     = cast(maybe [*] BorrowFieldEntry, request.address)
        .capacity = count
    }

    #[Swag.NoInline]
    mtd set(value: *s32) { .data![0].value = value
        .data[0].marker = 7 }

    #[Swag.NoInline]
    mtd entry()->maybe *BorrowFieldEntry => ref .data![0]

    #[Swag.NoInline]
    mtd get()->maybe *s32
    {
        let found = .entry()
        if found
        {
            return found.value
        }
        return null
    }
}

#test
{
    var value = 33
    var cache: BorrowFieldCache
    cache.reserve(1)
    cache.set(ref value)
    let first = cache.get()
    cache.reserve(2)
    Swag.require(first == ref value and deref unwrap first == 33)
}

#test
{
    var value = 34
    var cache: BorrowFieldCache
    cache.reserve(1)
    cache.set(ref value)

    let entry = unwrap cache.entry()
    let slot  = ref entry.marker
    cache.set(ref value)
    Swag.require(deref slot == 7)
    Swag.require(borrowFieldAllowForwardedSlotAcrossSet(ref cache, ref value) == 7)
}

#[Swag.NoInline]
func borrowFieldIdentity(value: maybe *s32)->maybe *s32 => value

#test
{
    var value = 41
    var cache: BorrowFieldCache
    cache.reserve(1)
    cache.set(ref value)
    let entry     = unwrap cache.entry()
    let copied    = entry.value
    let forwarded = borrowFieldIdentity(entry.value)
    cache.reserve(2)
    Swag.require(copied == ref value and forwarded == ref value)
    Swag.require(deref unwrap copied == 41 and deref unwrap forwarded == 41)
}

// Copying a field must not change the original accessor snapshot shared by entry.
func borrowFieldRejectEntry(cache: *BorrowFieldCache)->s32
{
    let entry  = unwrap cache.entry()
    let copied = entry.value
    Swag.assert(copied != null)
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return entry.marker
}

func borrowFieldRejectForwardedSlot(cache: *BorrowFieldCache)->s32
{
    let entry = unwrap cache.entry()
    let slot  = borrowFieldIdentity(ref entry.marker)
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref unwrap slot
}

func borrowFieldAllowForwardedSlotAcrossSet(cache: *BorrowFieldCache, value: *s32)->s32
{
    let entry = unwrap cache.entry()
    let slot  = borrowFieldIdentity(ref entry.marker)
    cache.set(value)
    return deref unwrap slot
}

#[Swag.NoInline]
func borrowFieldCacheIdentity(cache: *BorrowFieldCache)->*BorrowFieldCache => cache

// The accessor can sit between storage-preserving calls on either side.
func borrowFieldRejectForwardedOwner(cache: *BorrowFieldCache)->s32
{
    let entry = unwrap borrowFieldCacheIdentity(cache).entry()
    let slot  = borrowFieldIdentity(ref entry.marker)
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref unwrap slot
}

struct BorrowFieldView { data: maybe [*] BorrowFieldEntry }
impl BorrowFieldCache
{
    #[Swag.NoInline]
    mtd view()->BorrowFieldView
    {
        var result: BorrowFieldView
        result.data = .data
        return result
    }
}

// A copied aggregate can still contain a view into the owner's allocation.
func borrowFieldRejectView(cache: *BorrowFieldCache)->s32
{
    let view = cache.view()
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return view.data![0].marker
}

func borrowFieldRejectViewField(cache: *BorrowFieldCache)->s32
{
    let view = cache.view()
    let data = view.data
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return data![0].marker
}

func borrowFieldRejectDirectViewField(cache: *BorrowFieldCache)->s32
{
    let data = cache.view().data
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return data![0].marker
}

func borrowFieldRejectLocalViewField()->s32
{
    var cache: BorrowFieldCache
    cache.reserve(1)
    let view = cache.view()
    let data = view.data
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return data![0].marker
}

func borrowFieldRejectAliasedViewField(cache: *BorrowFieldCache)->s32
{
    let view    = cache.view()
    let viewPtr = ref view
    let data    = viewPtr.data
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return data![0].marker
}

struct BorrowFieldNestedView { view: BorrowFieldView }
impl BorrowFieldCache
{
    #[Swag.NoInline]
    mtd nestedView()->BorrowFieldNestedView => BorrowFieldNestedView{.view()}
}

func borrowFieldRejectNestedView(cache: *BorrowFieldCache)->s32
{
    let returned = cache.nestedView()
    let view     = returned.view
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return view.data![0].marker
}

func borrowFieldRejectDirectNestedView(cache: *BorrowFieldCache)->s32
{
    let view = cache.nestedView().view
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return view.data![0].marker
}

func borrowFieldRejectCopyFirst(cache: *BorrowFieldCache, chooseSlot: bool)->s32
{
    let entry   = unwrap cache.entry()
    var pointer = entry.value
    if chooseSlot
    {
        pointer = ref entry.marker
    }
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref unwrap pointer
}

func borrowFieldRejectSlotFirst(cache: *BorrowFieldCache, chooseCopy: bool)->s32
{
    let entry = unwrap cache.entry()
    var pointer: maybe *s32 = ref entry.marker
    if chooseCopy
    {
        pointer = entry.value
    }
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref unwrap pointer
}

#[Swag.NoInline]
func borrowFieldSelect(cache: *BorrowFieldCache, chooseSlot: bool)->maybe *s32
{
    let entry = unwrap cache.entry()
    if chooseSlot
    {
        return ref entry.marker
    }
    return entry.value
}

func borrowFieldRejectSelectedSlot(cache: *BorrowFieldCache, chooseSlot: bool)->s32
{
    let pointer = borrowFieldSelect(cache, chooseSlot)
    cache.reserve(2)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref unwrap pointer
}

// The unknown copied field still carries its original conservative lifetime bound.
func borrowFieldRejectEscapingLocal()->maybe *s32
{
    var value = 53
    var cache: BorrowFieldCache
    cache.reserve(1)
    cache.set(ref value)
    return borrowFieldIdentity(cache.get())     // swc-expected-error {{sanity_err_borrow_escape}}
}
