#global #[Swag.StrictSafety]
#global public
using Core

// What a function receives as 'const' does not end, so a caller can keep its views.

struct Pool
{
    names: Array!{String}
}

impl Pool
{
    mtd const reset()
        where ends .names     // swc-expected-error {{sema_err_clause_const_receiver}}
    {}

    // Right.
    mtd const count()->u64 => .names.count
}

// Right: the call has a 'const' receiver.
func keepsTheView(pool: *Pool)->u64
{
    if pool.names.count == 0
    {
        return 0
    }

    let name = pool.names[0].toString()
    discard pool.count()
    return name.count
}
