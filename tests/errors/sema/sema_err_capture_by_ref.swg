#global private

struct Counter
{
    value: s32
}

// A closure inside another one cannot take the address of a read-only capture to write it.
#test
{
    var number = 0
    let bad    = func|number|()
    {
        let inner = func|ref number|() { number += 1; }     // swc-expected-error {{sema_err_capture_by_ref}}
        inner()
    }

    bad()
}

#test
{
    var counter: Counter
    let bad = func|counter|()
    {
        let inner = func|ref counter|() { counter.value += 1; }     // swc-expected-error {{sema_err_capture_by_ref}}
        inner()
    }

    bad()
}

func set(value: *s32) { deref value = 1; }

// Neither can a writable address of a part of it be taken, which a `let` allows.
#test
{
    var counter: Counter
    let bad = func|counter|()->s32
    {
        set(ref counter.value)     // swc-expected-error {{sema_err_cannot_cast_const}}
        return counter.value
    }

    discard bad()
}
