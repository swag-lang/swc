#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Ui", "Low", "High")]
using Core

// A closure given to a parameter that nothing keeps, gives back or leaves to a task runs during the call: it has the executor and the
// locks of the caller.

#[Swag.Level("Ui")]
var g_Ui: Swag.Executor

#[Swag.BoundTo("g_Ui")]
var g_Order: [4] u32

#[Swag.Level("Low")]
var g_Low: Swag.Mutex

#[Swag.GuardedBy("g_Low")]
var g_Ranks: [4] u32

#[Swag.Level("High")]
var g_High: Swag.Mutex

#[Swag.GuardedBy("g_High")]
var g_Total: u32

struct Table
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    ranks: [4] u32
}

struct Keeper
{
    action: maybe func||()
}

func isBefore(a, b: u32, less: func||(u32, u32)->bool)->bool
{
    return less(a, b)
}

func runs(action: func||())
{
    action()
}

func runsThroughAnother(action: func||())
{
    let copy = action
    runs(copy)
    runs(func|ref action|() { action() })
}

// It calls itself, so that a clause tells what it does beside the closure.
func runsTwice(action: func||(), count: u32)
    where never locks
{
    action()
    if count != 0
    {
        runsTwice(action, count - 1)
    }
}

func runsInATask(action: func||()) fail
{
    var group: Swag.TaskGroup
    group.spawn(action)
    try group.join()
}

func keeps(keeper: *Keeper, action: func||())
{
    keeper.action = action     // swc-expected-error {{strict_err_stored_capture}}
}

func runsAPlainOne(action: func())
{
    action()
}

func runsUnderItsLock(action: func||())
{
    Swag.scopedLock(ref g_High)
    action()     // swc-expected-error {{strict_err_lock_order}}
}

public
{
    func keepsInSilence(keeper: *Keeper, action: func||())
    {
        keeper.action = action     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    }

    func givesBack(action: func||())->(func||())
    {
        return action
    }

    func says(keeper: *Keeper, action: func||())
        where keeper.action keeps action
    {
        keeper.action = action
    }

    func neverLocks(action: func||())
        where never locks
    {
        action()
    }

    func locksInAClosure()
        where never locks
    {
        neverLocks(func() { Swag.scopedLock(ref g_Low)     // swc-expected-error {{strict_err_effect}}
            g_Ranks[0] = 1 })
    }
}

func inATask() fail
    where on g_Ui
{
    try runsInATask(func() { g_Order[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func isKept(keeper: *Keeper)
    where on g_Ui
{
    keeps(keeper, func() { g_Order[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func isKeptAsSaid(keeper: *Keeper)
    where on g_Ui
{
    says(keeper, func() { g_Order[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func isGivenBack()->(func||())
    where on g_Ui
{
    return givesBack(func() { g_Order[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func isPlain()
    where on g_Ui
{
    runsAPlainOne(func() { g_Order[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func isGivenTwice(keeper: *Keeper)
    where on g_Ui
{
    let action = func() { g_Order[0] = 1 }     // swc-expected-error {{strict_err_unguarded_storage}}
    runs(action)
    keeps(keeper, action)
}

func withoutTheLock()
{
    runs(func() { g_Ranks[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func afterTheLock()
{
    scope
    {
        Swag.scopedLock(ref g_Low)
        g_Ranks[1] = 1
    }

    runs(func() { g_Ranks[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func withTheLockOfAnother(a, b: *Table)
{
    Swag.scopedLock(ref a.lock)
    a.ranks[0] = 1
    runs(func|b|() { b.ranks[0] = 1 })     // swc-expected-error {{strict_err_unguarded_storage}}
}

func takesItTwice()
{
    Swag.scopedLock(ref g_Low)
    runs(func() { Swag.scopedLock(ref g_Low)     // swc-expected-error {{strict_err_lock_order}}
        g_Ranks[0] = 1 })
}

func takesALowerOne()
{
    Swag.scopedLock(ref g_High)
    g_Total = 1
    runs(func() { Swag.scopedLock(ref g_Low)     // swc-expected-error {{strict_err_lock_order}}
        g_Ranks[0] = 1 })
}

func takesItInAnother()
{
    Swag.scopedLock(ref g_Low)
    runs(func() { runs(func() { Swag.scopedLock(ref g_Low)     // swc-expected-error {{strict_err_lock_order}}
        g_Ranks[0] = 1 }) })
}

func waits(task: *Swag.Task)
    where waits Anything
{
    task.wait()
}

func waitsInAClosure(task: *Swag.Task)
    where never locks
{
    runs(func|task|() { waits(task) })     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_effect}}
}

func waitsUnderALock(task: *Swag.Task)
{
    Swag.scopedLock(ref g_Low)
    runs(func|task|() { waits(task) })     // swc-expected-error {{strict_err_lock_order}}
}

func waitsForItself(task: *Swag.Task)
    where on g_Ui
{
    runs(func() { runs(func() { closesIt() }) })     // swc-expected-error {{strict_err_lock_order}}
    discard task
}

func closesIt()
    where waits g_Ui
{
    g_Ui.close()
}

// Right: the function says that its closure waits.
func saysItWaits(task: *Swag.Task)
    where waits Anything
{
    runs(func|task|() { waits(task) })
}

// Right: the comparison of a sort.
func onTheUi(a, b: u32)->bool
    where on g_Ui
{
    return isBefore(a, b, func(x, y) => g_Order[x & 3] < g_Order[y & 3])
}

// Right: a private function runs where its closure needs it.
func withoutAClause(a, b: u32)->bool
{
    return isBefore(a, b, func(x, y) => g_Order[x & 3] < g_Order[y & 3])
}

func callsIt(a, b: u32)->bool
    where on g_Ui
{
    return withoutAClause(a, b)
}

// Right: the caller has the lock.
func underTheLock(a, b: u32)->bool
{
    Swag.scopedLock(ref g_Low)
    return isBefore(a, b, func(x, y) => g_Ranks[x & 3] < g_Ranks[y & 3])
}

func underTheLockOfATable(table: *Table, a, b: u32)->bool
{
    Swag.scopedLock(ref table.lock)
    return isBefore(a, b, func|table|(x, y) => table.ranks[x & 3] < table.ranks[y & 3])
}

func inAClosureOfAClosure()
{
    Swag.scopedLock(ref g_Low)
    runs(func() { runs(func() { g_Ranks[0] = 1 }) })
}

// Right: what holds the clause of the caller.
func withTheClause()
    where holds g_Low
{
    runs(func() { g_Ranks[0] = 1 })
}

func holdsForIt()
{
    Swag.scopedLock(ref g_Low)
    withTheClause()
}

// Right: the closure takes a higher lock.
func takesAHigherOne()
{
    Swag.scopedLock(ref g_Low)
    runsTwice(func() { Swag.scopedLock(ref g_High)
        g_Total = 1 }, 2)
    neverLocks(func() { g_Ranks[0] = 1 })
}

// Right: nothing is held, and the same closure is given twice.
func givenToBoth()
{
    let action = func() { Swag.scopedLock(ref g_Low)
        g_Ranks[0] = 1 }
    runs(action)
    runsThroughAnother(action)
    action()
}
