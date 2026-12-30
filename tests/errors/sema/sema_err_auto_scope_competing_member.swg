#global private

struct First { value: s32 }
struct Second { value: s32 }

impl First
{
    mtd readFrom(other: *Second)->s32
    {
        with other
        {
            return .value     // swc-expected-error {{sema_err_auto_scope_competing_member}}
        }
    }
}

func readNested(first: *First, second: *Second)->s32
{
    with first
    {
        with second
        {
            return .value     // swc-expected-error {{sema_err_auto_scope_competing_member}}
        }
    }
}

enum Color { Red, Blue }
struct Palette { Red: Color = .Blue }

func echo(color: Color)->Color => color

impl Palette
{
    mtd choose()->Color
    {
        let color: Color = .Red     // swc-expected-error {{sema_err_auto_scope_competing_member}}
        return color
    }

    mtd pass()->Color
    {
        return echo(.Red)     // swc-expected-error {{sema_err_auto_scope_competing_member}}
    }
}

func assign(first: *First, second: *Second)
{
    with first
    {
        with second
        {
            .value = 7     // swc-expected-error {{sema_err_auto_scope_competing_member}}
        }
    }
}

func contextualWith(palette: *Palette)->Color
{
    with palette
    {
        let color: Color = .Red     // swc-expected-error {{sema_err_auto_scope_competing_member}}
        return color
    }
}
