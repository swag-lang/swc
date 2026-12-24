#global private

struct Pool
{
    count: u64
}

impl Pool
{
    mtd const size()->u64 where ends .count     // swc-expected-error {{sema_err_clause_const_receiver}}
    {
        return .count
    }
}
