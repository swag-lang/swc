#global private

// A scalar or pointer global whose address no use binds can only change through its own direct
// stores or a call, so a loop that writes through pointers may keep it in a register. Every
// other way of reaching it must still be observed.

var g_TableStorage: [64] u64
var g_PrivateTable: maybe [*] u64
var g_PrivateCount: u64

var g_TakenCount:   u64
var g_TakenAddress: maybe *u64

var g_DirectCount: u64
var g_CalledCount: u64

#[Swag.NoInline]
func takeCountAddress() { g_TakenAddress = ref g_TakenCount }

#[Swag.NoInline]
func bumpCalledCount() { g_CalledCount += 1 }

// Pointer stores in the loop; the table and the count are private and stay invariant.
#[Swag.NoInline]
func fillPrivateTable()->u64
{
    var sum = 0_u64
    for i in 64_u32
    {
        g_PrivateTable![i] = cast(u64, i) * 3
        if i < g_PrivateCount
        {
            sum += g_PrivateTable![i]
        }
    }
    return sum
}

// The address escaped in another function: a store through any pointer may be that global.
#[Swag.NoInline]
func countThroughEscapedAddress(slots: [*] u64, target: *u64)->u64
{
    var seen = 0_u64
    for i in 8
    {
        deref target = cast(u64, i) + 100
        slots[i]     = g_TakenCount
        seen         += g_TakenCount
    }
    return seen
}

// A direct read-modify-write of the global inside the loop must be read back every time.
#[Swag.NoInline]
func countDirectWrites(slots: [*] u64)->u64
{
    var seen = 0_u64
    for i in 8
    {
        slots[i]      = g_DirectCount
        g_DirectCount += 2
        seen          += g_DirectCount
    }
    return seen
}

// A call may write the global.
#[Swag.NoInline]
func countAcrossCalls(slots: [*] u64)->u64
{
    var seen = 0_u64
    for i in 8
    {
        slots[i] = g_CalledCount
        bumpCalledCount()
        seen += g_CalledCount
    }
    return seen
}

#test
{
    g_PrivateTable = ref g_TableStorage[0]
    g_PrivateCount = 10
    Swag.require(fillPrivateTable() == 135)

    var slots: [8] u64
    takeCountAddress()
    g_TakenCount = 0
    Swag.require(countThroughEscapedAddress(ref slots[0], unwrap g_TakenAddress) == 828)
    Swag.require(slots[7] == 107)

    g_DirectCount = 1
    Swag.require(countDirectWrites(ref slots[0]) == 80)
    Swag.require(slots[7] == 15)

    g_CalledCount = 0
    Swag.require(countAcrossCalls(ref slots[0]) == 36)
    Swag.require(slots[7] == 7)

    g_PrivateCount = 13
    var target = 0_u64
    Swag.require(readPrivateAroundStores(ref target, false) == 26)
    Swag.require(target == 20 and g_DirectCount == 99)
    Swag.require(readPrivateAroundStores(ref target, true) == 26)
    Swag.require(target == 24)
    g_CalledCount = 0
    var laterSlots: [4] u64
    Swag.require(readBeforeLaterCall(ref laterSlots[0]) == 6)
    Swag.require(laterSlots[0] == 0 and laterSlots[3] == 3 and g_CalledCount == 4)
}

// A straight-line pointer store and a write of another private global do not
// invalidate this cell. Both branch outcomes must still observe the writes.
#[Swag.NoInline]
func readPrivateAroundStores(target: *u64, alternate: bool)->u64
{
    let before = g_PrivateCount
    deref target  = before + 7
    g_DirectCount = 99
    if alternate
    {
        deref target = before + 11
    }
    return before + g_PrivateCount
}

// The call follows both reads in source order, but reaches them on the next trip.
#[Swag.NoInline]
func readBeforeLaterCall(slots: [*] u64)->u64
{
    var sum = 0_u64
    for i in 4
    {
        slots[i] = g_CalledCount
        sum      += g_CalledCount
        bumpCalledCount()
    }
    return sum
}
