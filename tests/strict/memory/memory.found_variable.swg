#global #[Swag.StrictSafety]
#global private
using Core

// A call gives back a variable, or a part of one. What goes in through this result is in the variable, which does not show its first value
// any more.

struct Leaf
{
    items: Array!{u64}
    size:  u64
}

struct Run
{
    #[Swag.View]
    leaf: maybe *Leaf
}

struct Top
{
    before: Run
    run:    Run
}

struct Holder
{
    #[Swag.View]
    run: *Run
}

func same(run: *Run)->*Run
    where result from run => run

func runOf(top: *Top)->*Run
    where result from top => ref top.run

func fill(run: *Run, leaf: *Leaf)
    where run.leaf keeps leaf
{
    run.leaf = leaf
}

func fillHeld(holder: *Holder, leaf: *Leaf)
    where holder.run.leaf keeps leaf
{
    holder.run.leaf = leaf
}

func storedThroughTheResult()->u64
{
    var run: Run
    let found = same(ref run)
    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
    }

    let shown = run.leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}

func storedThroughTwoCalls()->u64
{
    var run: Run
    let found = same(same(ref run))
    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
    }

    let shown = run.leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}

func storedInAPart()->u64
{
    var top: Top
    let found = runOf(ref top)
    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
    }

    let shown = top.run.leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}

func keptByACall()->u64
{
    var run: Run
    let found = same(ref run)
    if true
    {
        var leaf: Leaf
        fill(found, ref leaf)
    }

    let shown = run.leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}

func keptBehindAField()->u64
{
    var run: Run
    var holder = Holder{same(ref run)}
    if true
    {
        var leaf: Leaf
        fillHeld(ref holder, ref leaf)
    }

    let shown = run.leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}

func storedBehindAField()->u64
{
    var run: Run
    var holder = Holder{same(ref run)}
    if true
    {
        var leaf: Leaf
        holder.run.leaf = ref leaf
    }

    let shown = run.leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}

func readBefore()->u64
{
    var run: Run
    let found = same(ref run)
    let shown = run.leaf
    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
        found.leaf = null
    }

    return shown ? shown.size : 0
}
