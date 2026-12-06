#global private

// A constraint admits Add, so a misspelled enum member in the selected body is reported
// instead of silently making the operator unavailable and blaming the call site.
struct AutoScopeOpBox
{
    value: s32
}

impl AutoScopeOpBox
{
    mtd const opBinary!{op: Swag.Operator}(other: AutoScopeOpBox)->AutoScopeOpBox
        where op == .Add
    {
        #static if op == .Addd     // swc-expected-error {{sema_err_cannot_compute_auto_scope}}
        {
            return AutoScopeOpBox{.value + other.value}
        }
        return AutoScopeOpBox{.value + other.value}
    }
}

#test
{
    let a = AutoScopeOpBox{1}
    let b = AutoScopeOpBox{2}

    // The failed body already explains the error; the operands themselves remain valid.
    Swag.require((a + b).value == 3)
}

#test
{
    let y = .C     // swc-expected-error {{sema_err_cannot_compute_auto_scope}}
}

struct Color { value: u32 }
func fill(color: Color) { discard color }
func fillMany(colors: Color...) { discard colors }

#test
{
    fill(.Red)     // swc-expected-error {{sema_err_cannot_compute_auto_scope}}
}

#test
{
    fillMany(.Red)     // swc-expected-error {{sema_err_cannot_compute_auto_scope}}
}
