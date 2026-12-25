#global private

// Two 'using' fields that reach a member across as many fields do not let the order of the declaration pick one.

struct LentLeft
{
    x: s32
}

struct LentRight
{
    x: s32
    y: s32
}

impl LentLeft
{
    const Side = 1
    mtd const side()->s32 => .x
}

impl LentRight
{
    const Side = 2
    mtd const side()->s32 => .x
}

struct LentBoth
{
    using left:  LentLeft
    using right: LentRight
}

struct LentOuter
{
    using both: LentBoth
}

struct LentShared
{
    using left:  *LentLeft
    using right: LentRight
}

func readBoth(value: LentBoth)->s32 => value.x     // swc-expected-error {{ambiguous member 'x': 'using' fields 'left' and 'right' both lend it}}

func readNested(value: LentOuter)->s32 => value.x     // swc-expected-error {{sema_err_ambiguous_lent_member}}

func readShared(value: LentShared)->s32 => value.x     // swc-expected-error {{sema_err_ambiguous_lent_member}}

func callBoth(value: LentBoth)->s32 => value.side()     // swc-expected-error {{sema_err_ambiguous_lent_member}}

func readConstant()->s32 => LentBoth.Side     // swc-expected-error {{sema_err_ambiguous_lent_member}}

#assert(#nameof(LentBoth.x) == "x")     // swc-expected-error {{sema_err_ambiguous_lent_member}}

// Only one field lends the name, and a qualifier tells which of two is meant.
func readQualified(value: LentBoth)->s32 => value.y + value.left.x + value.right.x + value.right.side()
