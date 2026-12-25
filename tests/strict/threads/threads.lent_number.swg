#global #[Swag.StrictSafety]
#global public
using Core

// A number that a structure copies stays in the structure: the task that has the structure cannot reach the parameter.

struct Batch
{
    first:  u64
    values: [..] u64
}

func saysNothing(values: [..] u64, first: u64)
{
    var batch = Batch{first: first, values: values}
    parallel for |ref batch| index in batch.values.count     // swc-expected-error {{strict_err_missing_clause}}
    {
        batch.values[index] = batch.first + index
    }
}

// Right: only `values` goes to the turns.
func fill(values: [..] u64, first: u64)
    where lends values
{
    var batch = Batch{first: first, values: values}
    parallel for |ref batch| index in batch.values.count
    {
        batch.values[index] = batch.first + index
    }
}
