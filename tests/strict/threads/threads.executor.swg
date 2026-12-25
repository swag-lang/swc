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
    where ends g_Title
{
    g_Title = String.from(text)
}

func setFromAnywhere(text: string)
    where ends g_Title
{
    g_Title = String.from(text)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func callsFromAnywhere()
    where ends g_Title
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

// Right.
func callsFromTheExecutor()
    where on g_Ui
    where ends g_Title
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
