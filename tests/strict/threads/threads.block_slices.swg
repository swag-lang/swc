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

func overlaps(values: [..] u8, count: u64)
    where lends values
{
    var batch = Batch{values: values, first: 0}
    parallel for |ref batch| index in count
    {
        let start = index * BlockSize
        let body  = batch.values[start + HeadSize until start + HeadSize + BlockSize]
        batch.values[start] = 1
        body[BlockSize - 1] = 2     // swc-expected-error {{strict_err_shared_write}}
    }
}

func changesTheSlice(values: [..] u8, count: u64)
    where lends values
{
    var batch = Batch{values: values, first: 0}
    parallel for |ref batch| index in count
    {
        batch.values[index] = 1     // swc-expected-error {{strict_err_shared_write}}
        batch.values        = batch.values[1 until]
    }
}

struct Two
{
    source: [..] const u8
    target: [..] u8
}

func fromAnother(values: [..] u8, count: u64)
    where lends values
{
    // Both can show the same bytes.
    var two = Two{source: values[1 until], target: values}
    parallel for |ref two| index in count
    {
        two.target[index] = two.source[index]     // swc-expected-error {{strict_err_shared_write}}
    }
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
