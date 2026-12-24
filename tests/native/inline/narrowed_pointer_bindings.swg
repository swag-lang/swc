#global private

// A nullable pointer that flow narrowing proved non-null can feed an inlined call, as a
// receiver or as an argument bound to a non-null pointer parameter. The binding is initialized
// once in the caller, where the proof holds, and the body works through the same object.

struct NarrowedCounter
{
    value: s32
}

struct NarrowedHolder
{
    counter: maybe *NarrowedCounter
}

impl NarrowedCounter
{
    #[Swag.Inline]
    mtd bump(step: s32)->s32
    {
        .value += step
        return .value
    }
}

#[Swag.Inline]
func narrowedAdd(counter: *NarrowedCounter, step: s32)->s32
{
    counter.value += step
    return counter.value
}

#[Swag.NoInline]
func narrowedFind(counters: [*] NarrowedCounter, count: s32, wanted: s32)->maybe *NarrowedCounter
{
    for i in count
    {
        if counters[i].value == wanted
        {
            return ref counters[i]
        }
    }

    return null
}

#[Swag.NoInline]
func narrowedReceiverAfterReturn(counters: [*] NarrowedCounter)->s32
{
    let counter = narrowedFind(counters, 3, 20)
    if not counter
    {
        return -1
    }
    return counter.bump(5) + counter.bump(1)
}

#[Swag.NoInline]
func narrowedArgumentInBranch(counters: [*] NarrowedCounter, wanted: s32)->s32
{
    let counter = narrowedFind(counters, 3, wanted)
    if counter
    {
        return narrowedAdd(counter, 7)
    }
    return -1
}

#[Swag.NoInline]
func narrowedMemberReceiver(holder: *NarrowedHolder)->s32
{
    if not holder.counter
    {
        return -1
    }
    discard holder.counter.bump(2)
    return narrowedAdd(holder.counter, 3)
}

#test
{
    var counters: [3] NarrowedCounter
    counters[0].value = 10
    counters[1].value = 20
    counters[2].value = 30

    Swag.require(narrowedReceiverAfterReturn(ref counters[0]) == 51)
    Swag.require(counters[1].value == 26)
    Swag.require(narrowedReceiverAfterReturn(ref counters[0]) == -1)

    Swag.require(narrowedArgumentInBranch(ref counters[0], 30) == 37)
    Swag.require(counters[2].value == 37)
    Swag.require(narrowedArgumentInBranch(ref counters[0], 99) == -1)

    var holder = NarrowedHolder{counter: ref counters[0]}
    Swag.require(narrowedMemberReceiver(ref holder) == 15)
    Swag.require(counters[0].value == 15)

    var empty: NarrowedHolder
    Swag.require(narrowedMemberReceiver(ref empty) == -1)
}
