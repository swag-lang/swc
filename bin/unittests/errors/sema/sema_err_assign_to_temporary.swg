#global private

struct TemporaryPair
{
    x: s32
    y: s32
}

struct TemporaryOuter
{
    inner:  TemporaryPair
    values: [3] s32
}

struct TemporaryIndexBox
{
    first: s32
}

impl TemporaryIndexBox
{
    mtd opIndexSet(index: s32, value: s32)
    {
        .first = index + value
    }
}

struct TemporaryIndexHolder
{
    box: TemporaryIndexBox
}

struct TemporaryCounter
{
    hits: s32
}

impl TemporaryCounter
{
    mtd bump() { .hits += 1 }
}

struct TemporaryList
{
    items: [2] TemporaryPair
}

impl TemporaryList
{
    mtd const last()->TemporaryPair => .items[1]
}

struct TemporaryStack!{T}
{
    items: [2] T
}

impl TemporaryStack
{
    mtd const back()->T => .items[1]
}

func makeTemporaryPair()->TemporaryPair => {1, 2}
func makeTemporaryOuter()->TemporaryOuter => {}
func makeTemporaryValues()->[3] s32 => [1, 2, 3]
func makeTemporaryHolder()->TemporaryIndexHolder => {}
func makeTemporaryCounter()->TemporaryCounter => {}

#test
{
    makeTemporaryPair().x = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    makeTemporaryPair().y += 1     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    (makeTemporaryPair()).x = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    makeTemporaryOuter().inner.x = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    makeTemporaryOuter().values[1] = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    makeTemporaryValues()[0] = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    makeTemporaryHolder().box[0] = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    var list: TemporaryList
    list.last().x = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    var stack: TemporaryStack!{TemporaryOuter}
    stack.back().inner.y = 5     // swc-expected-error {{sema_err_assign_to_temporary}}
}

#test
{
    // A method that changes its receiver is refused the copy as well.
    makeTemporaryCounter().bump()     // swc-expected-error {{sema_err_cannot_cast_const}}
}
