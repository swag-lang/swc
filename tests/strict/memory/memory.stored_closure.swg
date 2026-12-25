#global #[Swag.StrictSafety]
#global private
using Core

// A type without a clause only takes functions that need none, wherever the value goes: in a field, an element, a variable, a first value or a
// result, by a literal or by a function that gives it.

struct Window
{
    items: Array!{u64}
}

struct Button
{
    #[Swag.View]
    onClick: maybe func||(*Window)
    tag:     u64
}

struct Panel
{
    button: Button
    #[Swag.View]
    list:   [2] maybe func||(*Window)
}

struct Plain
{
    onClick: maybe func(*Window)
}

// The first value of a field, for each object.
struct Ready
{
    #[Swag.View]
    onClick: maybe func||(*Window) = ref clearAll     // swc-expected-error {{strict_err_missing_clause}}
}

func clearAll(window: *Window)
    where ends any Window
{
    window.items.clear()
}

func quiet(window: *Window)
{
    discard window
}

func hidden(window: *Window)
{
    window.items.clear()
}

tls var g_Button: Button
tls var g_First:  maybe func||(*Window) = ref clearAll     // swc-expected-error {{strict_err_missing_clause}}
tls var g_Quiet:  Button = {onClick: ref quiet}

tls var g_Second: Button =
{     // swc-expected-error {{strict_err_missing_clause}}
    onClick: ref clearAll
}

internal func inAnElement(panel: *Panel)
{
    panel.list[1] = func||(window) { clearAll(window) }     // swc-expected-error {{strict_err_missing_clause}}
}

internal func inALiteral(panel: *Panel)
{
    panel.button = Button{onClick: ref clearAll}     // swc-expected-error {{strict_err_missing_clause}}
}

internal func inAVariable()
{
    g_Button.onClick = func||(window) { clearAll(window) }     // swc-expected-error {{strict_err_missing_clause}}
}

internal func inAnotherVariable(out: *maybe func||(*Window))
{
    deref out = func||(window) { clearAll(window) }     // swc-expected-error {{strict_err_missing_clause}}
}

internal func asPlain(plain: *Plain)
{
    plain.onClick = ref clearAll     // swc-expected-error {{strict_err_missing_clause}}
}

internal func ofTheSource(button: *Button)
{
    button.onClick = ref hidden     // swc-expected-error {{strict_err_missing_clause}}
}

internal func oneOfTwo(button: *Button, count: u64)
{
    button.onClick = count == 0 ? ref clearAll : ref quiet     // swc-expected-error {{strict_err_missing_clause}}
}

internal func byAList(button: *Button)
{
    let list: [2] func||(*Window) = [ref clearAll, ref quiet]     // swc-expected-error {{strict_err_missing_clause}}
    button.onClick = list[0]
}

internal func byALocal(button: *Button)
{
    var local: Button
    let same = ref local
    same.onClick = func||(window) { clearAll(window) }
    deref button = local     // swc-expected-error {{strict_err_missing_clause}}
}

internal func inAResult()->Button
{
    var button: Button
    button.onClick = ref clearAll     // swc-expected-error {{strict_err_missing_clause}}
    return button
}

internal func inALiteralResult()->Button
{
    return {onClick: func||(window) { clearAll(window) }}     // swc-expected-error {{strict_err_missing_clause}}
}

// The object is made here, and the caller has it.
internal func inANewObject()->*Button
{
    let button = Memory.new!{Button}()
    button.onClick = func||(window) { clearAll(window) }     // swc-expected-error {{strict_err_missing_clause}}
    return button
}

func put!{T}(goal: *T, value: T)
{
    deref goal = value
}

internal func byAGeneric(goal: *func||(*Window))
{
    put(goal, func||(window: *Window) { clearAll(window) })     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
}

// ------------------------------------------------------------------------------------------------
// Right

internal func quietOnes(panel: *Panel)
{
    panel.button.onClick = func||(window) { discard window }
    panel.list[0]        = ref quiet
}

internal func given(button: *Button, run: func||(*Window))
    where button keeps run
{
    button.onClick = run
}

// The closure stays in the function, which sees what it does.
internal func inAVariableOfItsOwn(window: *Window)
    where ends window.items
{
    var button: Button
    button.onClick = func||(window) { window.items.clear() }
    let run = button.onClick
    if run
    {
        run(window)
    }
}
