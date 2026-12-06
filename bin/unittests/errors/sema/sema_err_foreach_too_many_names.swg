#global private

struct CustomVisitTooManyNames
{
    values: [2] s32 = [10, 20]
}

impl CustomVisitTooManyNames
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
        where not ptr
    {
        for idx in 2
        {
            #inject(stmt, item = me.values[idx], index = idx)
        }
    }
}

#test
{
    var arr: [2] s32 = [1, 2]
    for v, i, j in arr {}     // swc-expected-error {{sema_err_foreach_too_many_names}}
}

#test
{
    var values = CustomVisitTooManyNames{}
    for value, ordinal, extra in values {}     // swc-expected-error {{sema_err_too_many_aliases}}
}

#test
{
    var arr: [2] s32 = [1, 2]
    for _, _, _ in arr {}     // swc-expected-error {{sema_err_foreach_too_many_names}}
}

#test
{
    var values = CustomVisitTooManyNames{}
    for _, _, _ in values {}     // swc-expected-error {{sema_err_too_many_aliases}}
}
