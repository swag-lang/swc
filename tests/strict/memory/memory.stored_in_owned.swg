#global #[Swag.StrictSafety]
#global private
using Core

// `other` and `run` are the same object, and an address goes to memory that the object owns, where only one of the two names has it. A call
// that receives the other name reads it too. A store to a field of the object itself is in `memory.found_variable.swg`.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Row
{
    #[Swag.View]
    leaf: maybe *Leaf
}

struct Run
{
    #[Swag.View]
    leaves: Array!{*Leaf}
    rows:   Array!{Row}
}

func same(run: *Run)->*Run
    where result from run
{
    return run
}

func addedToList()->u64
{
    var run: Run
    let other = same(ref run)
    if true
    {
        var leaf: Leaf
        other.leaves.add(ref leaf)
    }

    return run.leaves.count != 0 ? run.leaves[0].count : 0     // swc-expected-error {{strict_err_ended_view}}
}

func setInList()->u64
{
    var run: Run
    let other = same(ref run)
    if true
    {
        var leaf: Leaf
        if other.leaves.count != 0
        {
            other.leaves[0] = ref leaf
        }
    }

    return run.leaves.count != 0 ? run.leaves[0].count : 0     // swc-expected-error {{strict_err_ended_view}}
}

func firstCount(run: *const Run)->u64
{
    if run.rows.count != 0
    {
        let last = run.rows[0].leaf
        return last ? last.count : 0
    }

    return 0
}

func readByCall()->u64
{
    var run: Run
    let other = same(ref run)
    if true
    {
        var leaf: Leaf
        if other.rows.count != 0
        {
            other.rows[0].leaf = ref leaf
        }
    }

    return firstCount(ref run)     // swc-expected-error {{strict_err_ended_view}}
}

func addedToVariable()->u64
{
    var run: Run
    let other = same(ref run)
    if true
    {
        var leaf: Leaf
        run.rows.add({ref leaf})
    }

    return firstCount(other)     // swc-expected-error {{strict_err_ended_view}}
}

struct Out
{
    count: u64
    run:   Run
}

func inside(out: *Out)->*Run
    where result from out
{
    return ref out.run
}

func addedToPart()->u64
{
    var out: Out
    let other = inside(ref out)
    if true
    {
        var leaf: Leaf
        out.run.rows.add({ref leaf})
    }

    return firstCount(other)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the object is still there.
func stillThere()->u64
{
    var run:  Run
    var leaf: Leaf
    let other = same(ref run)
    other.leaves.add(ref leaf)
    return run.leaves.count != 0 ? run.leaves[0].count : 0
}

func stillInRows()->u64
{
    var run:  Run
    var leaf: Leaf
    let other = same(ref run)
    other.rows.add({ref leaf})
    run.leaves.add(ref leaf)
    return firstCount(ref run) + firstCount(other)
}
