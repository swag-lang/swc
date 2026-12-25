#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Work", "Table")]
using Core

// A promise has one end that gives, and an end that is dropped closes it, so that nobody waits for nothing. Who has this end owes a
// value, and waits for nothing before.

#[Swag.Level("Work")]
var g_Work: Swag.Executor

#[Swag.Level("Table")]
var g_Lock: Swag.Mutex

var g_Kept: Swag.Promise!{u32}     // swc-expected-error {{strict_err_not_sendable}}

#[Swag.NoCopy]
struct Job
{
    giver:  Swag.Promise!{u32}
    number: u64
}

struct Holder
{
    #[Swag.View]
    job: maybe *Job
}

func bothEndsInOneTask()->u32
{
    let (giver, receiver) = Swag.promise!{u32}()
    let value = catch receiver.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
    giver.give(1)
    return value
}

func waitsForAnother(giver: #move Swag.Promise!{u32}, other: *const Swag.Promised!{u32})
    where waits Anything
{
    // Who owes 'other' can wait for 'giver'.
    giver.give(catch other.wait() orelse 0)     // swc-expected-error {{strict_err_lock_order}}
}

func waitsInACall(giver: #move Swag.Promise!{u32}, other: *const Swag.Promised!{u32})
    where waits Anything
{
    waits(other)     // swc-expected-error {{strict_err_lock_order}}
    giver.give(1)
}

func waits(other: *const Swag.Promised!{u32})
    where waits Anything
{
    discard catch other.wait() orelse 0
}

func callsUnknown(run: func())
{
    let (giver, _) = Swag.promise!{u32}()
    run()     // swc-expected-error {{strict_err_lock_order}}
    giver.give(1)
}

func onOnePath(isEarly: bool)->u32
{
    let (giver, receiver) = Swag.promise!{u32}()
    if isEarly
    {
        giver.give(1)
    }

    return catch receiver.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func ownedByAStruct()->u32
{
    var (giver, receiver) = Swag.promise!{u32}()
    let job   = Job{giver: #move giver, number: 1}
    let value = catch receiver.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
    job.giver.give(1)
    return value
}

func givesNothing(_: #move Swag.Promise!{u32})
{     // swc-expected-error {{strict_err_lock_order}}
}

func roundALoop(count: u64)
{
    var giver: Swag.Promise!{u32}
    for count
    {
        var (next, _) = Swag.promise!{u32}()
        giver = #move next     // swc-expected-error {{strict_err_lock_order}}
    }
}

func underALock(receiver: *const Swag.Promised!{u32})
    where waits Anything
{
    Swag.scopedLock(ref g_Lock)
    discard catch receiver.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func inATask(receiver: #move Swag.Promised!{u32}) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|#move receiver|() { discard catch receiver.wait() orelse 0 })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()
}

func onAnExecutor(receiver: *const Swag.Promised!{u32})
    where on g_Work
    where waits Anything
{
    // The task that gives it can be behind this one.
    discard catch receiver.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func inAGlobal(giver: #move Swag.Promise!{u32})
{
    g_Kept = #move giver     // swc-expected-error {{strict_err_not_sendable}}
}

func behindAPointer(giver: #move Swag.Promise!{u32}, place: *Swag.Promise!{u32})
{
    deref place = #move giver     // swc-expected-error {{strict_err_not_sendable}}
}

func fromAPointer(job: *Job, other: *Job)
{
    other.giver = #move job.giver     // swc-expected-error {{strict_err_moved_value}} {{strict_err_not_sendable}}
}

func taken(job: *Job)->u32
{
    let (_, receiver) = Swag.promise!{u32}()
    let mine          = #move job.giver
    let value         = catch receiver.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
    mine.give(1)
    return value     // swc-expected-error {{strict_err_moved_value}}
}

func keepsAPointer(holder: *const Holder)
{
    if holder.job     // swc-expected-error {{strict_err_not_sendable}}
    {}
}

func inAnArray(giver: #move Swag.Promise!{u32})
{
    var list: Array!{Swag.Promise!{u32}}
    list.add(#move giver)     // swc-expected-error {{strict_err_not_sendable}}
}

func givesAView(giver: #move Swag.Promise!{string}, text: string)
{
    giver.give(text)     // swc-expected-error {{strict_err_not_sendable}}
}

func givesAPromise(giver: #move Swag.Promise!{Swag.Promise!{u32}})
{
    var (inner, _) = Swag.promise!{u32}()
    giver.give(#move inner)     // swc-expected-error {{strict_err_not_sendable}}
}

func calls(what: func||())
{
    what()
}

func inACallback()->u32
{
    var (giver, receiver) = Swag.promise!{u32}()
    var value = 0_u32
    calls(func|ref receiver, ref value|() { value = catch receiver.wait() orelse 0; })     // swc-expected-error {{strict_err_lock_order}}
    giver.give(1)
    return value
}

func failsBefore(giver: #move Swag.Promise!{u32}) fail
{
    try mayFail()     // swc-expected-error {{strict_err_lock_order}}
    giver.give(1)
}

func mayFail() fail
{
    fail Swag.BaseError{"always"}
}

func inAClosure(giver: #move Swag.Promise!{u32})->Swag.MovedFunc!{func||()}
{
    // The type of a closure does not say what it captured.
    return func|#move giver|() { giver.give(1); }     // swc-expected-error {{strict_err_not_sendable}}
}

// Right: its end gives the value on each path.
func givesAtTheEnd(giver: #move Swag.Promise!{u32}) fail
{
    defer giver.give(1)
    try mayFail()
}

// Right.
func givenByAChild()->u32 fail
{
    let (giver, receiver) = Swag.promise!{u32}()
    var group: Swag.TaskGroup
    group.spawn(func|#move giver|() { giver.give(1); })
    let value = catch receiver.wait() orelse 0
    try group.join()
    return value
}

// Right.
func givenBefore()->u32
{
    let (giver, receiver) = Swag.promise!{u32}()
    giver.give(1)
    return catch receiver.wait() orelse 0
}

// Right: its end closes the promise.
func closedBefore()->u32
{
    var (giver, receiver) = Swag.promise!{u32}()
    scope
    {
        let own = #move giver
        discard own
    }

    return catch receiver.wait() orelse 0
}

// Right.
func givesUnderALock(giver: #move Swag.Promise!{u32})
{
    Swag.scopedLock(ref g_Lock)
    giver.give(1)
}

// Right.
func gives(giver: #move Swag.Promise!{u32}, isEarly: bool)
{
    if isEarly
    {
        giver.give(1)
        return
    }

    giver.give(2)
}

// Right.
func passesOn()->u32
{
    var (giver, receiver) = Swag.promise!{u32}()
    gives(#move giver, true)
    return catch receiver.wait() orelse 0
}

// Right.
func inAStruct(giver: #move Swag.Promise!{u32})->Job
{
    return {giver: #move giver, number: 1}
}

// Right.
func runs(job: #move Job)
{
    job.giver.give(cast(u32, job.number))
}

// Right.
func throughAStruct()->u32
{
    var (giver, receiver) = Swag.promise!{u32}()
    var job = inAStruct(#move giver)
    runs(#move job)
    return catch receiver.wait() orelse 0
}

// Right.
func assigned()->u32
{
    var other: Swag.Promise!{u32}
    let (giver, receiver) = Swag.promise!{u32}()
    other = #move giver
    other.give(1)
    return catch receiver.wait() orelse 0
}

// Right: one for each turn.
func inTurns(count: u64)->u32
{
    var sum: u32
    for count
    {
        let (giver, receiver) = Swag.promise!{u32}()
        giver.give(1)
        sum += catch receiver.wait() orelse 0
    }

    return sum
}

// Right.
func byAnExecutor()->u32
{
    let (giver, receiver) = Swag.promise!{u32}()
    var task: Swag.Task
    task.submit(func|#move giver|() { giver.give(1); }, executor: ref g_Work)
    return catch receiver.wait() orelse 0
}

// Right.
func givesAText(giver: #move Swag.Promise!{String})
{
    var text = String.from("done")
    giver.give(#move text)
}
