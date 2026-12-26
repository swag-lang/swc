#global #[Swag.StrictSafety]
#global private
using Core

// `where lends work`, for a closure, says that several tasks can run it before the call returns: it is checked as the body of a loop.
// `where lends work to group` says that one task of this group runs it.

struct Shown
{
    values: [..] u32
}

struct Row
{
    values: [4] u32
    sum:    Swag.AtomicValue!{u32}
}

// Right: several tasks run the closure, in a loop or in a group.
func byLoop(count: u32, work: func||(u32))
    where lends work
{
    let shown = ref work
    parallel for |shown| index in count
    {
        (deref shown)(cast(u32, index))
    }
}

func byReference(count: u32, work: func||(u32))
    where lends work
{
    parallel for |ref work| index in count
    {
        work(cast(u32, index))
    }
}

func byTasks(work: func||(u32)) fail
    where lends work
{
    var group: Swag.TaskGroup
    let shown = ref work
    group.spawn(func|shown|() { (deref shown)(1); })
    group.spawn(func|shown|() { (deref shown)(2); })
    (deref shown)(3)
    try group.join()
}

// Right: it gives the closure to another one that says the same.
func passesOn(work: func||(u32))
    where lends work
{
    byLoop(4, work)
}

// Right: one task has a copy of it.
func oneTask(group: *Swag.TaskGroup, work: func||())
    where lends work to group
{
    group.spawn(work)
}

func saysNothing(work: func||(u32))
{
    byLoop(4, work)     // swc-expected-error {{strict_err_missing_clause}}
}

func saysOneTask(group: *Swag.TaskGroup, work: func||(u32))
    where lends work to group
{
    group.spawn(func||() { Swag.assert(true); })
    byLoop(4, work)     // swc-expected-error {{strict_err_missing_clause}}
}

func sharesOneTask(group: *Swag.TaskGroup, count: u32, work: func||())
    where lends work to group
{
    group.spawn(func||() { Swag.assert(true); })
    parallel for |ref work| index in count
    {
        Swag.assert(index < 100)
        work()     // swc-expected-error {{strict_err_shared_write}}
    }
}

// The caller can end its closure before the task runs.
func showsTheClosure(group: *Swag.TaskGroup, work: func||())
    where lends work to group
{
    let shown = ref work
    group.spawn(func|shown|() { (deref shown)(); })     // swc-expected-error {{strict_err_not_sendable}}
}

func outlivesTheCall(group: *Swag.TaskGroup, work: func||())
    where lends work
{
    group.spawn(work)     // swc-expected-error {{strict_err_missing_clause}}
}

func addsInALocal()->u32
{
    var sum = 0_u32
    byLoop(4, func|ref sum|(_) { sum += #wrap 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
    return sum
}

func addsByAnother()->u32
{
    var sum = 0_u32
    passesOn(func|ref sum|(_) { sum += #wrap 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
    return sum
}

func writesItsOwnCopy()
{
    var sum = 0_u32
    byLoop(4, func|var sum|(_) { sum += #wrap 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesByNumber(values: [..] u32)
{
    byLoop(4, func|values|(index) { values[index] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

// The second call of a function is judged as the first one.
func writesInTheSecond(values: [..] u32)
{
    byLoop(4, func|values|(index) { Swag.assert(values[index] != 1); })
    byLoop(4, func|values|(index) { values[index] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesOverARange(values: [..] u32)
{
    byLoop(4, func|values|(from)
    {
        for i in cast(u64, from) until 4
        {
            values[i] = 1     // swc-expected-error {{strict_err_untrusted_operation}}
        }
    })
}

func writesPartsByNumber(values: [..] u32)
{
    let parts = Swag.partsOf(values, 1)
    byLoop(4, func|const parts|(index) { parts[index][0] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesBehindAView(values: [..] u32)
{
    let shown = Shown{values}
    byLoop(4, func|const shown|(index) { shown.values[index] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesAField(row: *Row)
{
    byLoop(4, func|row|(index) { row.values[index & 3] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func fillsAll(values: [..] u32)
{
    for ref value in values
    {
        deref value = 1
    }
}

func writesInACall(values: [..] u32)
{
    byLoop(4, func|values|(_) { fillsAll(values); })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesInOneOfTwo(values: [..] u32, isFirst: bool)
{
    let reads  = func|values|(index: u32) { Swag.assert(values[index] != 1); }
    let writes = func|values|(index: u32) { values[index] = 1; }
    byLoop(4, isFirst ? reads : writes)     // swc-expected-error {{strict_err_untrusted_operation}}
}

struct Kept
{
    work: func||(u32)
}

func runsAStoredOne(kept: *const Kept)
{
    byLoop(4, kept.work)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesInALoop(values: [..] u32)
{
    parallel for |values| _ in 4_u64
    {
        byLoop(4, func|values|(index)     // swc-expected-error {{strict_err_shared_write}}
        {
            values[index] = 1     // swc-expected-error {{strict_err_untrusted_operation}}
        })
    }
}

func readsWhileATaskWrites(values: [..] u32) fail
    where lends values
{
    var group: Swag.TaskGroup
    group.spawn(func|values|() { values[0] = 1; })
    byLoop(4, func|values|(index) { Swag.assert(values[index] != 1); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func writesBeforeTheJoin()->u32 fail
{
    var sum = 0_u32
    var group: Swag.TaskGroup
    oneTask(ref group, func|ref sum|() { sum += #wrap 1; })
    sum += #wrap 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    return sum
}

func givesTwice()->u32 fail
{
    var sum  = 0_u32
    var group: Swag.TaskGroup
    let adds = func|ref sum|() { sum += #wrap 1; }
    oneTask(ref group, adds)
    oneTask(ref group, adds)     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
    return sum
}

// Right: the closure reads what it captured, or uses atomics, or writes in its own variables.
func onlyReads(values: [..] const u32)->u32
{
    var limit = 100_u32
    limit += 1
    byLoop(4, func|values, ref limit|(index)
    {
        var sum: u32
        for value in values
        {
            sum += #wrap value
        }

        Swag.assert(sum != index and index < limit)
    })
    return limit
}

func countsWithAnAtomic(row: *Row)->u32
{
    var sum: Swag.AtomicValue!{u32}
    byLoop(4, func|ref sum, row|(index)
    {
        discard sum.add(index)
        discard row.sum.add(1)
    })
    return sum.load()
}

// Right: one task writes, and the caller waits for it.
func addsInOneTask()->u32 fail
{
    var sum = 0_u32
    var group: Swag.TaskGroup
    oneTask(ref group, func|ref sum|() { sum += #wrap 1; })
    try group.join()
    oneTask(ref group, func|ref sum|() { sum += #wrap 1; })
    try group.join()
    return sum
}

// Right: somebody read the call.
func saysWhy(values: [..] u32)
{
    #[Swag.Trusted("Each task writes the element of its own number.")]
    scope
    {
        byLoop(4, func|values|(index) { values[index] = 1; })
    }
}
