#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Ui", "Disk")]
using Core

// The ways to reach what is bound to an executor, and to wait for this one.

#[Swag.Level("Ui")]
var g_Ui: Swag.Executor

#[Swag.Level("Disk")]
var g_Disk: Swag.Executor

#[Swag.BoundTo("g_Ui")]
var g_Count: u32

struct Window
{
    id: u32
    #[Swag.BoundTo("g_Ui")]
    title: String
}

func counts()
    where on g_Ui
{
    g_Count += #wrap 1
}

func readsAField(window: *const Window)->u64
{
    return window.title.length
}

public
{
    func setTitle(window: *Window)
        where ends window.title
    {
        window.title.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
    }

    func throughAPrivateOne(window: *const Window)->u64
    {
        return readsAField(window)     // swc-expected-error {{strict_err_missing_clause}}
    }

    func onAnotherExecutor()
        where on g_Disk
    {
        counts()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func inAGroup() fail
{
    var group: Swag.TaskGroup
    group.spawn(func() { counts(); })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()
}

func inALoop()
    where on g_Ui
{
    parallel for 4 { g_Count = 1; }     // swc-expected-error {{strict_err_unguarded_storage}}
}

func waitsInATask() fail
{
    var group: Swag.TaskGroup
    group.spawn(func() { waitsForTheUi(); })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()
}

func toAnotherExecutor()
    where waits Disk
{
    var task: Swag.Task
    task.submit(func() { counts(); }, executor: ref g_Disk)     // swc-expected-error {{strict_err_missing_clause}}
    task.wait()
}

func toAnyExecutor(executor: *Swag.Executor, task: *Swag.Task)
{
    task.submit(func() { counts(); }, executor: executor)     // swc-expected-error {{strict_err_missing_clause}}
}

func calledHereToo()
    where waits Ui
{
    // It is then a function of the interface too, that waits for itself.
    let work = func() { counts(); }
    var task: Swag.Task
    task.submit(work, executor: ref g_Ui)
    work()
    task.wait()     // swc-expected-error {{strict_err_lock_order}}
}

func asAValue()->func()
{
    return ref counts     // swc-expected-error {{strict_err_missing_clause}}
}

func waitsForAnyTask(task: *Swag.Task)
    where on g_Ui
{
    task.wait()     // swc-expected-error {{strict_err_lock_order}}
}

func closesItself()
    where on g_Ui
{
    g_Ui.close()     // swc-expected-error {{strict_err_lock_order}}
}

func waitsForALowerOne()
    where on g_Disk
{
    var task: Swag.Task
    task.submit(func() { counts(); }, executor: ref g_Ui)
    task.wait()     // swc-expected-error {{strict_err_lock_order}}
}

func waitsForTheUi()
    where waits g_Ui
{
    var task: Swag.Task
    task.submit(func() { counts(); }, executor: ref g_Ui)
    task.wait()
}

func throughACall()
    where on g_Ui
{
    waitsForTheUi()     // swc-expected-error {{strict_err_lock_order}}
}

func saysTheWrongOne()
    where waits g_Disk
{
    waitsForTheUi()     // swc-expected-error {{strict_err_missing_clause}}
}

func underALock(lock: *Swag.Mutex)
{
    Swag.scopedLock(lock)
    waitsForTheUi()     // swc-expected-error {{strict_err_lock_order}}
}

// Right: the disk never waits for the interface.
func waitsForAHigherOne()
    where on g_Ui
{
    var task: Swag.Task
    task.submit(func() { discard "a".count; }, executor: ref g_Disk)
    task.wait()
}

// Right: nothing waits for the work.
func submitsToItself(task: *Swag.Task)
    where on g_Ui
{
    task.submit(func() { counts(); }, executor: ref g_Ui)
}

// Right: a window that nobody else has.
func makesAWindow()->u64
{
    var window: Window
    window.title.append("a")
    return window.title.length
}

// Right: the private function runs where its caller does.
func readsOnTheUi(window: *const Window)->u64
    where on g_Ui
{
    return readsAField(window)
}

// Right: a group from the interface, whose children do not touch it.
func joinsOnTheUi()->u32 fail
    where on g_Ui
{
    var total: Swag.AtomicValue!{u32}
    var group: Swag.TaskGroup
    for 4 { group.spawn(func|ref total|() { total.add(1); }); }
    try group.join()
    return total.load() + #wrap g_Count
}
