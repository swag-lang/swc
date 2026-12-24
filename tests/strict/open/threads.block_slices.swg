#global #[Swag.StrictSafety]
#global public
using Core

// Each turn takes the parts of its own block, with bounds that are the index times a constant.

const HeadSize  = 4_u64
const BlockSize = 16_u64

struct Batch
{
    values: [..] u8
    first:  u64
}

// Right: two turns never have the same block.
func fill(values: [..] u8, count: u64)
    where lends values
{
    var batch = Batch{values: values, first: 0}
    parallel for |ref batch| index in count
    {
        let start = index * BlockSize
        let head  = batch.values[start until start + HeadSize]
        let body  = batch.values[start + HeadSize until start + BlockSize]
        head[0] = 1
        body[0] = 2
    }
}
