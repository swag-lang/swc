#global #[Swag.StrictSafety]
#global private

// What a task finds behind a variable is what the code wrote there before the task ends. What the code only writes later does not count,
// unless a loop brings it back.

struct Holder
{
    #[Swag.View]
    values: [..] u32
}

struct Box
{
    #[Swag.Level("Box")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock"), Swag.View]
    values: [..] u32
}

func givesItBackToTheNextLoop(a, b: [..] u32)
{
    var holder = Holder{a}
    for _ in 2
    {
        parallel for |const holder, b| i in b.count
        {
            b[i] = holder.values[0]     // swc-expected-error {{strict_err_shared_write}}
        }

        holder.values = b
    }
}

func givesItBackThroughTwoLoops(a, b: [..] u32)
{
    var holder = Holder{a}
    var other  = Holder{a}
    for _ in 3
    {
        for _ in 2
        {
            parallel for |const holder, b| i in b.count
            {
                b[i] = holder.values[0]     // swc-expected-error {{strict_err_shared_write}}
            }

            holder = other
        }

        other.values = b
    }
}

func givesItBackByContinue(a, b: [..] u32, stops: bool)
{
    var holder = Holder{a}
    var turn   = 0_u32
    while turn < 4
    {
        turn += 1
        if turn & 1 != 0
        {
            holder.values = b
            continue
        }

        parallel for |const holder, b| i in b.count
        {
            b[i] = holder.values[0]     // swc-expected-error {{strict_err_shared_write}}
        }

        if stops
        {
            break
        }
    }
}

func storesBeforeTheLoop(a, b: [..] u32)
{
    var holder = Holder{a}
    if a.count != 0
    {
        holder.values = b
    }

    parallel for |const holder, b| i in b.count
    {
        b[i] = holder.values[0]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func storesBeforeTheJoin(a, b: [..] u32)
{
    var holder = Holder{a}
    var group: Swag.TaskGroup
    group.spawn(func|const holder|() { discard holder.values[0] })
    holder.values = b     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func guardedStoreBeforeTheJoin(a, b: [..] u32)
{
    var box = Box{values: a}
    var group: Swag.TaskGroup
    scope
    {
        Swag.scopedLock(ref box.lock)
        box.values = a
    }

    group.spawn(func|ref box|()
    {
        Swag.scopedLock(ref box.lock)
        box.values[0] = 1
    })
    scope
    {
        Swag.scopedLock(ref box.lock)
        box.values = b
    }

    b[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func joinsOnOneWayOnly(a, b: [..] u32, isShort: bool)
{
    var holder = Holder{a}
    var group: Swag.TaskGroup
    group.spawn(func|const holder|() { discard holder.values[0] })
    if isShort
    {
        catch group.join()
    }

    holder.values = b     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

// Right. The loop is over, and nothing brings the later value back to it.
func storesAfterTheLoop(a, b: [..] u32)
{
    var holder = Holder{a}
    parallel for |const holder, b| i in b.count
    {
        b[i] = holder.values[0]
    }

    holder.values = b
}

// Right. The value of another turn never comes back.
func startsAgainEachTime(a, b: [..] u32)
{
    for _ in 2
    {
        var holder = Holder{a}
        parallel for |const holder, b| i in b.count
        {
            b[i] = holder.values[0]
        }
    }

    var last = Holder{b}
    last.values[0] = 1
}

// Right.
func storesAfterTheJoin(a, b: [..] u32)
{
    var holder = Holder{a}
    var group: Swag.TaskGroup
    group.spawn(func|const holder, b|() { b[0] = holder.values[0] })
    catch group.join()
    holder.values = b
    holder.values[0] = 1
}
