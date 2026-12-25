#global private

const Limit = 3

func one(values: *Array) where ends values[0]     // swc-expected-error {{sema_err_clause_place}}
{
    discard values
}

func two() where ends Limit     // swc-expected-error {{sema_err_clause_place}}
{}

func three() where ends .items     // swc-expected-error {{sema_err_clause_place}}
{}

func four() where ends missing     // swc-expected-error {{sema_err_unknown_symbol}}
{}

func five() where ends one     // swc-expected-error {{sema_err_clause_place}}
{}

func six(values: *Array) where result from group     // swc-expected-error {{sema_err_clause_place}}
{
    discard values
}

#[Swag.EndsGroup]
func group() where ends any Array
{}

struct Array
{
    items: u64
}

impl Array
{
    mtd clear() where ends .item     // swc-expected-error {{sema_err_missing_struct_member}}
    {}

    mtd close() where ends any Array.item     // swc-expected-error {{sema_err_missing_struct_member}}
    {}
}
