#global #[Swag.StrictSafety]
#global private
using Core

// A closure that captured no object still ends those that its parameters name.

struct Target
{
    name: String
}

func wipes(target: *Target)
    where ends any Target.name
{
    target.name.clear()
}

func anElement(target, other: *Target, tag: u64)
    where ends any Target.name
{
    let text = target.name.toString()
    var all: Array!{func||(*Target)}
    all.add(func|tag|(one) { discard tag
        wipes(one) })
    all[0](other)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
