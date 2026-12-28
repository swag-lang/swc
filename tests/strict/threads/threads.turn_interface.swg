#global #[Swag.StrictSafety]
#global private

using Core

// Each turn can call a method of a shared interface that promises to write nothing. Another one can write behind it.

interface ISize
{
    mtd const size()->u64
        where never writes
}

interface ICount
{
    mtd const count()->u64
    mtd const fill(out: [..] u64)->u64
        where never writes
}

struct Fixed { value: u64 }

impl ISize for Fixed
{
    mtd const impl size()->u64
        where never writes => .value
}

struct Counter
{
    #[Swag.View]
    total: *u64
}

impl ICount for Counter
{
    mtd const impl count()->u64 { deref .total += 1
        return 1 }
    mtd const impl fill(out: [..] u64)->u64
        where never writes => out.count
}

func reads(out: [..] u64)
    where lends out
{
    var fixed: Fixed
    let shared: const ISize = ref fixed
    parallel for |out, shared| index in out.count { out[index] = shared.size() }
}

func counts(out: [..] u64, total: *u64)
    where lends out
    where lends total
{
    var counter = Counter{total}
    let shared: const ICount = ref counter
    parallel for |out, shared| index in out.count { out[index] = shared.count() }     // swc-expected-error {{strict_err_shared_write}}
}
