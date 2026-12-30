#global #[Swag.StrictSafety]
#global public

using Core

struct LabelView
{
    text: string = ""
}

struct LabelOwner
{
    text:  String
    label: LabelView
}

// A separate holder still shows what the deleted owner had.
func readsSeparate()->u64
{
    let owner = Memory.new!{LabelOwner}()
    owner.text = String.from("held text")
    let separate = LabelView{owner.text.toString()}
    Memory.delete(owner)
    return separate.text.count     // swc-expected-error {{strict_err_ended_view}}
}

// The choice can leave either parameter's holder alive.
func deletesAChoice(first, second: *LabelOwner, isFirst: bool)
    where ends first
    where ends second
    where drops LabelOwner
{
    let target = isFirst ? first : second
    Memory.delete(target)     // swc-expected-error {{strict_err_escaping_view}} swc-expected-error {{strict_err_ended_view}}
}

// The returned owner remains allocated. An independent local value supplies the drop.
func refreshes(owner: *LabelOwner, change: bool)->*LabelOwner
    where ends owner
    where drops LabelOwner
    where result from owner
{
    var spare: LabelOwner
    discard spare
    if change
    {
        owner.label.text = ""
        owner.text.clear()
    }

    return owner
}

func forwardsRefresh(owner: *LabelOwner, change: bool)->*LabelOwner
    where ends owner
    where drops LabelOwner
    where result from owner
{
    return refreshes(owner, change)
}

func keepsTheOldView()->u64
{
    let owner = Memory.new!{LabelOwner}()
    owner.text       = String.from("held text")
    owner.label.text = owner.text.toString()
    let separate     = LabelView{owner.text.toString()}
    let refreshed = forwardsRefresh(owner, true)
    let newSize = refreshed.label.text.count
    return newSize + separate.text.count     // swc-expected-error {{strict_err_ended_view}}
}

func returnsAStaleHolder(owner: *LabelOwner, change: bool)->*LabelOwner
    where ends owner
    where drops LabelOwner
    where result from owner
{
    var spare: LabelOwner
    discard spare
    if change
    {
        owner.text.clear()     // swc-expected-error {{strict_err_ended_view}}
    }

    return owner
}
