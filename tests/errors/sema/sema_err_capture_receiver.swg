#global private

struct Counter
{
    value: s32
}

impl Counter
{
    mtd add() { .value += 1; }
    mtd read()->s32 => .value
}

// A method that changes its receiver needs a copy captured with 'var'. One that only reads it does not.
#test
{
    var counter: Counter
    let bad = func|counter|()->s32
    {
        discard counter.read()
        counter.add()     // swc-expected-error {{sema_err_capture_receiver}}
        return counter.value
    }

    discard bad()
}
