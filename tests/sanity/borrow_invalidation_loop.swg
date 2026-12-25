#global private
// The variable of a loop views the element it visits, also when a collection provides the loop
// with an 'opVisit' macro. The view follows the rule of the other views of the collection. A
// method that drops elements in place ends their lifetime like one that moves the storage.
struct BorrowLoopItem
{
    value: s32
}

impl BorrowLoopItem
{
    mtd opDrop()
    {
        .value = -1
    }
}

struct BorrowLoopList!{T}
{
    buffer:   maybe [*] T
    count:    u64
    capacity: u64
}

impl BorrowLoopList
{
    mtd opDrop()
    {
        .clear()
        .resize(0)
    }

    private mtd resize(capacity: u64)
    {
        var req: Swag.AllocatorRequest
        req.address = .buffer
        req.size    = capacity * #sizeof(T)
        req.oldSize = .capacity * #sizeof(T)

        let alloc = unwrap Swag.getContext().allocator
        if capacity
        {
            alloc.realloc(ref req)
        }
        else if .buffer
        {
            req.size = req.oldSize
            alloc.free(ref req)
            req.address = null
        }

        .buffer   = cast(maybe [*] T, req.address)
        .capacity = capacity
    }

    mtd reserve(capacity: u64)
    {
        if capacity > .capacity
        {
            .resize(capacity)
        }
    }

    mtd addSlot()->*T
    {
        .reserve(.count + 1)
        let slot = unwrap .buffer + .count
        Swag.init(slot)
        .count += 1
        return slot
    }

    // Drops in place: the storage does not move.
    mtd removeBack()
    {
        .count -= 1
        Swag.drop(unwrap .buffer + .count)
    }

    mtd clear()
    {
        if .count
        {
            Swag.drop(unwrap .buffer, .count)
        }

        .count = 0
    }

    mtd const isFull()->bool => .count == .capacity
    mtd toSlice()->[..] T    => Swag.makeSlice(.buffer, .count)

    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        for visitIdx in .count
        {
            let element = unwrap .buffer + visitIdx
            #static if ptr
            {
                #inject(stmt, item = cast(*T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
        }
    }
}

func fill(list: *BorrowLoopList!{BorrowLoopItem})
{
    for i in 3
    {
        list.addSlot().value = cast(s32, i)
    }
}

func reserveThenReadLoopView()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    for item in list
    {
        list.reserve(64)     // swc-expected-error {{sanity_err_borrow_invalidated}}
        return item.value
    }

    return 0
}

func reserveThenReadLoopAddress()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    for ref item in list
    {
        list.reserve(64)     // swc-expected-error {{sanity_err_borrow_invalidated}}
        return item.value
    }

    return 0
}

func reserveThenReadBoundLoopView()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    for item in list where item.value == 1
    {
        let seen = item
        list.reserve(64)     // swc-expected-error {{sanity_err_borrow_invalidated}}
        return seen.value
    }

    return 0
}

func reserveThenReadSliceLoopView()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    for ref item in list.toSlice()
    {
        list.reserve(64)     // swc-expected-error {{sanity_err_borrow_invalidated}}
        return item.value
    }

    return 0
}

func removeThenReadLoopView()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    for item in list
    {
        list.removeBack()     // swc-expected-error {{sanity_err_borrow_invalidated}}
        return item.value
    }

    return 0
}

func clearThenReadElement()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    let item = unwrap list.buffer + 1
    list.clear()     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return item.value
}

// The inner loop reads its element again on every turn, after the change of the turn before.
func changeInInnerLoop()->s32
{
    var list:  BorrowLoopList!{BorrowLoopItem}
    var total: s32
    fill(ref list)
    for item in list
    {
        for i in 2
        {
            total += item.value + cast(s32, i)
            list.reserve(64)     // swc-expected-error {{sanity_err_borrow_invalidated}}
        }

        return total
    }

    return total
}

// The change comes after the last read of the element, and the loop ends there.
func changeThenLeave()->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    for item in list where item.value == 1
    {
        let value = item.value
        list.reserve(64)
        return value
    }

    return 0
}

// Each turn of the outer loop visits the list again: no element is read after the change.
func changeAfterInnerLoop()->s32
{
    var source: BorrowLoopList!{BorrowLoopItem}
    var list:   BorrowLoopList!{BorrowLoopItem}
    var total:  s32
    fill(ref source)
    for item in source
    {
        for previous in list where previous.value == item.value
        {
            return -1
        }

        for previous in list
        {
            total += previous.value
        }

        list.addSlot().value = item.value
    }

    return total
}

// Each turn takes the view again, so the arm that reads it never follows the arm that removes.
func removeInSiblingArm()->s32
{
    var list:      BorrowLoopList!{BorrowLoopItem}
    var total:     s32
    var remaining: u64 = 3
    fill(ref list)
    while remaining
    {
        remaining -= 1
        let item = unwrap list.buffer + remaining
        if item.value == 2
        {
            list.removeBack()
        }
        else if item.value > 0
        {
            total += item.value
        }
    }

    return total
}

#[Swag.NoInline]
func findItem(list: *BorrowLoopList!{BorrowLoopItem}, value: s32)->maybe *BorrowLoopItem
{
    for ref item in list where item.value == value
    {
        return item
    }

    return null
}

// The search found nothing on the path that changes the list, so no view is stale there.
func changeWhenNotFound(value: s32)->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    let found = findItem(ref list, value)
    if not found
    {
        list.reserve(64)
    }

    return found ? found.value : -1
}

func changeWhenFound(value: s32)->s32
{
    var list: BorrowLoopList!{BorrowLoopItem}
    fill(ref list)
    let found = findItem(ref list, value)
    if found != null
    {
        list.reserve(64)     // swc-expected-error {{sanity_err_borrow_invalidated}}
    }

    return found ? found.value : -1
}

struct BorrowLoopPair
{
    left:  BorrowLoopList!{BorrowLoopItem}
    right: BorrowLoopList!{BorrowLoopItem}
}

impl BorrowLoopPair
{
    mtd growLeft()  => .left.reserve(64)
    mtd growRight() => .right.reserve(64)
}

struct BorrowLoopHost
{
    pair: BorrowLoopPair
}

// The method changes one buffer of the nested value: only the views of that one are stale.
func changeSiblingBuffer()->s32
{
    var host: BorrowLoopHost
    fill(ref host.pair.left)
    let item = unwrap host.pair.left.buffer + 1
    host.pair.growRight()
    return item.value
}

func changeNestedBuffer()->s32
{
    var host: BorrowLoopHost
    fill(ref host.pair.left)
    let item = unwrap host.pair.left.buffer + 1
    host.pair.growLeft()     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return item.value
}

// Dropping elements that own nothing leaves their bytes as they were.
func clearPlainElements()->s32
{
    var list: BorrowLoopList!{s32}
    deref list.addSlot() = 5
    let item = unwrap list.buffer + 0
    list.clear()
    return item[0]
}

#test
{
    Swag.require(changeThenLeave() == 1)
    Swag.require(changeAfterInnerLoop() == 1)
    Swag.require(removeInSiblingArm() == 1)
    Swag.require(changeWhenNotFound(2) == 2)
    Swag.require(changeWhenNotFound(9) == -1)
    Swag.require(changeSiblingBuffer() == 1)
    Swag.require(clearPlainElements() == 5)
}
