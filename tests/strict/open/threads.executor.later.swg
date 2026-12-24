#global #[Swag.StrictSafety]
#global public
using Core

// What is bound to an executor is reached from it only, and who runs on it does not wait behind itself.

#[Swag.Level("Ui")]
var g_Ui: Swag.Executor

#[Swag.BoundTo("g_Ui")]
var g_Title: String

func setTitle(text: string)
    where on g_Ui
{
    g_Title = String.from(text)
}

func setFromAnywhere(text: string)
{
    g_Title = String.from(text)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func callsFromAnywhere()
{
    setTitle("a")     // swc-expected-error {{strict_err_missing_clause}}
}

func waitsForItself()
    where on g_Ui
{
    var task: Swag.Task!{void}
    task.submit(func() { setTitle("a"); }, executor: ref g_Ui)
    task.wait()     // swc-expected-error {{strict_err_lock_order}}
}

func submitsAnObligation(sender: #move Swag.Sender!{u32}, receiver: *Swag.Receiver!{u32})
    where on g_Ui
{
    var task: Swag.Task!{void}
    task.submit(func|#move sender|() { sender.send(1); }, executor: ref g_Ui)
    discard receiver.receive()     // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func callsFromTheExecutor()
    where on g_Ui
{
    setTitle("a")
}

// Right: another thread waits.
func waitsFromAnotherOne()
    where waits g_Ui
{
    var task: Swag.Task!{void}
    task.submit(func() { setTitle("a"); }, executor: ref g_Ui)
    task.wait()
}
