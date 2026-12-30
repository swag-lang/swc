#global #[Swag.StrictSafety]
#global private
using Core

struct Holder
{
    #[Swag.View]
    borrowed: maybe *const u64
}

// Both choices still contribute to the return contract.
func choseOther(first, second: *Holder, chooseFirst: bool)->*Holder
    where result from first
{
    return chooseFirst ? first : second     // swc-expected-error {{strict_err_wrong_result}}
}

func choseLocal(other: *Holder, chooseLocal: bool)->*Holder
    where result from other
{
    var local: Holder
    return chooseLocal ? ref local : other     // swc-expected-error {{strict_err_escaping_view}}
}

func choseEnded(first, second: *Holder, chooseFirst: bool)->*Holder
    where ends first
    where drops Holder
    where result from first or second
{
    let chosen = chooseFirst ? first : second
    Memory.delete(first)
    return chosen     // swc-expected-error {{strict_err_ended_view}}
}

struct Bag
{
    entries: Array!{u32}
}

// A mutation through a choice still affects either argument.
func clearsTheChoice(first, second: *Bag, chooseFirst: bool)->u32
    where ends first.entries
    where ends second.entries
{
    let view   = second.entries.toSlice()
    let chosen = chooseFirst ? first : second
    chosen.entries.clear()
    return view.count != 0 ? view[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}
