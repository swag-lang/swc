#global #[Swag.StrictSafety]
#global private

using Core

// Right code that is refused: a union without a tag, returned as it came. The same function with a structure is accepted.
union Shown
{
    address: u64
    #[Swag.View]
    shown: *const s32
}

func givesBack(r: Shown)->Shown => r
