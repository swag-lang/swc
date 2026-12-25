#global private

// A `const` capture only reads the variable, whose address it has.

struct Counter
{
    value: s32
}

impl Counter
{
    mtd set() { .value = 1; }
}

#test
{
    var counter: Counter
    let bad = func|const counter|() { counter.value = 2; }     // swc-expected-error {{sema_err_assign_to_capture}}
    bad()
}

#test
{
    var counter: Counter
    let bad = func|const counter|() { counter.set(); }     // swc-expected-error {{sema_err_cannot_cast_const}}
    bad()
}

#test
{
    var number = 0
    let bad    = func|const number|() { number += 1; }     // swc-expected-error {{sema_err_assign_to_capture}}
    bad()
}

#test
{
    var number = 0
    let bad    = func|const number|()->*s32 { return ref number; }     // swc-expected-error {{sema_err_cannot_cast_const}}
    discard bad()
}

#test
{
    var number = 0
    let bad    = func|const number|()
    {
        let inner = func|ref number|() { number = 1; }     // swc-expected-error {{sema_err_assign_to_capture}}
        inner()
    }

    bad()
}
