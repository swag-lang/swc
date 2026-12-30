#global private

func ambiguousRange()
{
    var total = 0_u64
    let low   = 2_u64
    let high  = 4_u64
    parallel for #cpu |ref total, step = low | high| (3)     // swc-expected-error {{parser_err_parallel_range_or}}
    {
        discard Swag.atomicAdd(ref total, step)
    }
}
