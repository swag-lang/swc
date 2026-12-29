#global #[Swag.StrictSafety, Swag.NeverLocks]
#global private
using Core

// Right code that is refused: the painter borrows an interface, which was given from outside. A function that adds to the list of the painter is
// refused, since what the interface has behind it can show this list, and no clause says that it does not.

interface IRender
{
    mtd flush()
}

struct Painter
{
    #[Swag.View]
    itf:  maybe IRender
    cmds: Array!{u32}
}

func draw(painter: *Painter)
    where ends painter
{
    painter.cmds.add(1)
}
