#global #[Swag.StrictSafety, Swag.NeverLocks]
#global internal
#global namespace TestMemoryLoopTurns

// A variable declared in a loop is another object at each turn. What the last one had ended with it, and this one does not have it: only a view
// kept out of the loop still shows it.

using Core

struct Leaf
{
    id: u32
}

struct Graph
{
    leaves: Array!{Leaf}
    #[Swag.View]
    first: maybe *Leaf
}

impl Graph
{
    mtd put(id: u32)
        where me keeps me
        where ends .leaves
    {
        .first = null
        .leaves.add({id: id})
        .first = ref .leaves[0]
    }

    mtd const read()->u32 => .first?.id orelse 0
}

struct Desk
{
    #[Swag.View]
    graph: maybe *const Graph
}

struct Lane
{
    #[Swag.View]
    tiles: [2] Swag.Tile!{u32}
}

func works(lane: *const Lane)
{
    discard lane
}

// Right: the inner loop adds to the graph of this turn.
func readsEach(count: u32)->u32
{
    var result: u32
    for i in count
    {
        var graph: Graph
        for k in 3_u32
        {
            graph.put(i + k)
        }

        result += graph.read()
    }

    return result
}

// Right: a loop left early, and one that goes on early.
func leavesEarly(count: u32)->u32
{
    var result: u32
    for i in count
    {
        var graph: Graph
        graph.put(i)
        if i == 2
        {
            continue
        }

        graph.put(i + 1)
        if i == 9
        {
            break
        }

        result += graph.read()
    }

    return result
}

// Right: the parts of an array of this turn, kept in an array of views.
func tilesEach(count: u64)->u32
{
    var result: u32
    for _ in count
    {
        var own: [64] u32
        let inner = Swag.tilesOf(own, 16, 4, 4)
        let lane  = Lane{[inner[0], inner[1]]}
        works(ref lane)
        result += own[0]
    }

    return result
}

// Right: the same in a loop whose turns run at the same time. This source never locks, so the function says that other tasks run here.
private func tilesOfTurns(rows: [..] [4] u32)
    where ends tls
{
    parallel for |const rows| index in 4
    {
        var own: [64] u32
        let inner = Swag.tilesOf(own, 16, 4, 4)
        let lane  = Lane{[inner[0], inner[1]]}
        works(ref lane)
        rows[index][0] = own[0]
    }
}

// Wrong: a variable of the function keeps the leaf of the last turn.
func keepsALeaf(count: u32)->u32
{
    var last: maybe *Leaf
    var result: u32
    for i in count
    {
        var graph: Graph
        if last     // swc-expected-error {{strict_err_ended_view}}
        {
            result += last.id
        }

        graph.put(i)
        last = graph.first
    }

    return result
}

// Wrong: the same through another graph.
func keepsInAGraph(count: u32)->u32
{
    var kept: Graph
    for i in count
    {
        var graph: Graph
        graph.put(i)
        kept.first = graph.first
    }

    return kept.read()     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the graph itself, in a struct.
func keepsTheGraph(count: u32)->u32
{
    var desk: Desk
    var result: u32
    for i in count
    {
        var graph: Graph
        result += desk.graph?.read() orelse 0     // swc-expected-error {{strict_err_ended_view}}
        graph.put(i)
        desk.graph = ref graph
    }

    return result
}

// Wrong: the end is in the same turn.
func endsInTheTurn(count: u32)->u32
{
    var result: u32
    for i in count
    {
        var graph: Graph
        graph.put(i)
        let first = graph.first
        graph.put(i + 1)
        result += first?.id orelse 0     // swc-expected-error {{strict_err_ended_view}}
    }

    return result
}
