#global #[Swag.StrictSafety]
#global public
using Core

// A closure in a variable of the program can be another one than the one it started with.

#[Swag.Level("Ui")]
var g_Ui: Swag.Executor

#[Swag.BoundTo("g_Ui")]
var g_Action: func||() = func() {}

#[Swag.Level("High")]
var g_High: Swag.Mutex

#[Swag.GuardedBy("g_High")]
var g_Total: u32

private func runs(action: func||()) { action() }

func quiet(action: func||())
    where never writes
    where never locks
{
    action()
}

func sets(action: func||())
    where on g_Ui
    where g_Action keeps action
{
    g_Action = action
}

func underNeverWrites()
    where never writes
    where on g_Ui
{
    quiet(g_Action)     // swc-expected-error {{strict_err_effect}}
}

func underNeverLocks()
    where never locks
    where on g_Ui
{
    quiet(g_Action)     // swc-expected-error {{strict_err_effect}}
}

func underALock()
    where on g_Ui
{
    Swag.scopedLock(ref g_High)
    g_Total = 1
    runs(g_Action)     // swc-expected-error {{strict_err_lock_order}}
}

func inATask() fail
    where on g_Ui
{
    var group: Swag.TaskGroup
    group.spawn(g_Action)     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}

// Right: a constant stays the same.
func withAConstant()
    where never writes
{
    const Nothing: func||() = func() {}
    quiet(Nothing)
    quiet(func() {})
}
