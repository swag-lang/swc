#global private

// Each partition has its own part of a variable captured with `reduce`: the loop only adds to it, with the operator that joins the parts.
#test
{
    var sum = 0_u64
    parallel for |reduce sum with +| index in 10
    {
        sum += sum & 1     // swc-expected-error {{sema_err_reduction_read}}
    }
}

#test
{
    var sum = 0_u64
    parallel for |reduce sum with +| index in 10
    {
        sum |= index     // swc-expected-error {{sema_err_reduction_read}}
    }
}

#test
{
    var sum = 0_u64
    parallel for |reduce sum with +| index in 10
    {
        sum = index     // swc-expected-error {{sema_err_reduction_read}}
    }
}

#test
{
    var sum = 0_u64
    parallel for |reduce sum with +| index in 10
    {
        let place = ref sum     // swc-expected-error {{sema_err_reduction_read}}
        deref place += index
    }
}

#test
{
    var sum = 0_u64
    parallel for |reduce sum with -| index in 10     // swc-expected-error {{sema_err_reduction_invalid}}
    {
        sum -= index
    }
}

// The sum of floating-point numbers depends on their order.
#test
{
    var sum = 0.0
    parallel for |reduce sum with +| index in 10     // swc-expected-error {{sema_err_reduction_invalid}}
    {
        sum += 1.0
    }
}

#test
{
    var sum = 0_u64
    let add = func|reduce sum with +|() { sum += 1; }     // swc-expected-error {{sema_err_reduction_invalid}}
    add()
}
