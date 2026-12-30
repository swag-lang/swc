#global private

func find(item: maybe *s32, calls: *s32)->maybe *s32
{
    deref calls += 1
    return item
}

func read(item: maybe *s32, calls: *s32)->s32
{
    defer deref calls += 10
    let ptr = find(item, calls) orelse return -1
    return deref ptr
}

func readProved(item: maybe *s32)->s32
{
    discard item orelse return -1
    return deref item
}

func keep(item: maybe *s32, result: *s32)
{
    let ptr = item orelse return
    deref result = deref ptr
}

func loop(first, second, third: maybe *s32)->s32
{
    var total = 0
    let values = [first, second, third]
    for value in values
    {
        defer total += 10
        let ptr = value orelse continue
        total += deref ptr
    }

    for value in values
    {
        defer total += 100
        let ptr = value orelse break
        total += deref ptr
    }

    scope(named)
    {
        defer total += 1000
        let ptr = second orelse break to named
        total += deref ptr
    }

    return total
}

struct Record
{
    value: maybe *s32
}

func readChain(item: maybe *Record)->s32
{
    let ptr = item?.value orelse return -1
    return deref ptr
}

func get(item: maybe *s32, exits: *s32)->s32 fail
{
    defer #fail deref exits += 10
    defer #nofail deref exits += 1
    let ptr = item orelse fail -2_s32
    return deref ptr
}

func orExit(item: maybe *s32, exits: *s32)->s32
{
    let value = catch get(item, exits) as problem orelse return assume cast(s32, problem)
    return value
}

func alwaysReturns()->s32
{
    const Nothing = cast(maybe *s32, null)
    let ptr = Nothing orelse return 7
    return deref ptr
}

#test
{
    var count, result: s32
    var item = 5
    Swag.require(read(ref item, ref count) == 5 and count == 11)
    Swag.require(read(null, ref count) == -1 and count == 22)
    Swag.require(readProved(ref item) == 5 and readProved(null) == -1)
    keep(null, ref result)
    Swag.require(result == 0)
    keep(ref item, ref result)
    Swag.require(result == 5)
    Swag.require(loop(ref item, null, ref item) == 1245)
    var record = Record{ref item}
    Swag.require(readChain(ref record) == 5)
    record.value = null
    Swag.require(readChain(ref record) == -1 and readChain(null) == -1)
    var exits: s32
    Swag.require(orExit(ref item, ref exits) == 5 and exits == 1)
    Swag.require(orExit(null, ref exits) == -2 and exits == 11)
    Swag.require(alwaysReturns() == 7)
}

struct Slot
{
    value: s32
}

struct Tracked
{
    slot: maybe *const Slot
    drops: maybe *s32
}

impl Tracked
{
    mtd opDrop()
    {
        if let counter = .drops
        {
            deref counter += 1
        }
    }
}

struct Owner
{
    slot: maybe *const Slot
}

impl Owner
{
    mtd const track(drops: *s32)->Tracked { return {.slot, drops} }
}

func readTemporary(owner: maybe *Owner, drops: *s32)->s32
{
    let value = owner?.track(drops).slot?.value orelse return -1
    return value
}

#test
{
    let slot = Slot{22}
    var owner = Owner{ref slot}
    var drops: s32
    Swag.require(readTemporary(null, ref drops) == -1 and drops == 0)
    Swag.require(readTemporary(ref owner, ref drops) == 22 and drops == 1)
    owner.slot = null
    Swag.require(readTemporary(ref owner, ref drops) == -1 and drops == 2)
}

struct Selection
{
    tracked:           Tracked
    value:             maybe *s32
    dropsBeforeReturn: s32
}

func selectOrLeave(owner: *Owner, item: maybe *s32, drops: *s32)->Selection
{
    return {tracked: owner.track(drops), value: item orelse return {dropsBeforeReturn: deref drops}}
}

func localOrLeave(owner: *Owner, item: maybe *s32, drops: *s32)->Selection
{
    let result = Selection{tracked: owner.track(drops), value: item orelse return {dropsBeforeReturn: deref drops}}
    return result
}

#test
{
    var owner: Owner
    var drops: s32
    let empty = selectOrLeave(ref owner, null, ref drops)
    Swag.require(empty.value == null and empty.dropsBeforeReturn == 0 and drops == 1)

    let local = localOrLeave(ref owner, null, ref drops)
    Swag.require(local.value == null and local.dropsBeforeReturn == 1 and drops == 2)

    var item = 5
    scope
    {
        let selection = selectOrLeave(ref owner, ref item, ref drops)
        Swag.require(selection.value != null and deref selection.value == 5 and drops == 2)
    }

    Swag.require(drops == 3)
}
