#global private

// A bare name that is a field fills that field. Before the first named value, it must stand at the place of the
// field, since it reads as a value placed in order anywhere else.
struct Vec2 {x, y: s32}
struct Box {name: string = "", width, height: s32 = 0}

#test
{
    let x = 1
    let y = 2
    discard Vec2{y, x}     // swc-expected-error {{sema_err_bare_name_misplaced}} {{sema_err_bare_name_misplaced}}
}

#test
{
    let x       = 1
    let y       = 2
    let v: Vec2 = {y, x}     // swc-expected-error {{sema_err_bare_name_misplaced}} {{sema_err_bare_name_misplaced}}
    discard v
}

#test
{
    let width = 3
    discard Box{width}     // swc-expected-error {{sema_err_bare_name_misplaced}}
}

#test
{
    let x     = 1
    let y     = 2
    let width = 3
    let here  = Vec2{x, y}
    let swap  = Vec2{x: y, y: x}
    let after = Box{name: "a", width}
    Swag.require(here.x == 1 and swap.x == 2 and after.width == 3)
}
