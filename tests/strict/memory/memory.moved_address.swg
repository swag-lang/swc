#global #[Swag.StrictSafety]
#global private

// An address that was moved out is not read: with `Safety(.Lifecycle)`, its bytes are replaced.

struct Shows
{
    #[Swag.View]
    cursor: *const u32
    value:  u32
}

#[Swag.Safety(.Lifecycle, true)]
func readAfterOneBranch(shown: *const u32, isMoved: bool)->u32
{
    var from = Shows{shown, 2}
    if isMoved
    {
        let into = #move from
        discard into
    }

    return deref from.cursor     // swc-expected-error {{strict_err_moved_value}}
}

// Right: the variable receives another value first.
#[Swag.Safety(.Lifecycle, true)]
func filledAgain(shown: *const u32, isMoved: bool)->u32
{
    var from = Shows{shown, 2}
    if isMoved
    {
        let into = #move from
        discard into
        from = Shows{shown, 3}
    }

    return deref from.cursor
}
