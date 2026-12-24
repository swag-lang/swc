// An invalid injected unary expression reports its diagnostic through the generated-source
// provenance chain instead of combining spans from two source views.

struct Values
{
    value: s32
}

impl Values
{
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item))
    {
        #inject(stmt, item = deref .value)     // swc-expected-error {{sema_err_deref_operand_type}}
    }
}

#test
{
    var values: Values
    for item in values     // swc-expected-note {{sema_note_expansion_invoked_here}}
    {
        discard item
    }
}
