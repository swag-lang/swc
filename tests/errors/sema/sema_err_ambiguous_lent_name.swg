#global private

// A name that a 'using' lends does not hide a declaration around the code.

enum LentColor
{
    LentRed
    LentGreen
}

const LentRed  = 7
const LentBlue = 1

func lentValue()->LentColor
{
    using LentColor
    return LentRed     // swc-expected-error {{ambiguous name 'LentRed'}}
}

namespace LentSpace
{
    const LentBlue = 2
    struct LentShape {}
}

struct LentShape {}

func lentConstant()->s32
{
    using LentSpace
    return LentBlue     // swc-expected-error {{sema_err_ambiguous_lent_name}}
}

func lentType()
{
    using LentSpace
    var shape: LentShape     // swc-expected-error {{sema_err_ambiguous_lent_name}}
    discard shape
}

// The declarations of the scope itself come before what it is lent, and the functions of a name are all
// candidates of a call.
func lentBeside()->s32
{
    using LentColor, LentSpace
    const LentGreen = 3
    const LentBlue  = 4
    return LentGreen + LentBlue
}
