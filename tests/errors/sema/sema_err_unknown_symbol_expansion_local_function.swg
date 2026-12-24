#global private

// A local function whose signature names an unknown type reports once,
// at its declaration in the expanded body, instead of restarting the expansion.

#[Swag.Macro]
func macTwice(v: s32)->s32
{
    func twice(x: Undeclared)->s32 => 0     // swc-expected-error {{sema_err_unknown_symbol}}
    return v + v
}

#[Swag.Mixin]
func mixTwice(v: s32)
{
    func twice(x: Missing)->s32 => 0     // swc-expected-error {{sema_err_unknown_symbol}}
}

#test
{
    Swag.require(macTwice(21) == 42)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#test
{
    mixTwice(21)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}
