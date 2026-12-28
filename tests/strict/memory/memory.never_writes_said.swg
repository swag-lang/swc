#global #[Swag.StrictSafety]
#global public
using Core

// A method that does not say that it ends nothing can end what a view shows, once a method of the module ends it without a clause.

struct Sweep
{
    edges:  Array!{s64}
    maxima: Array!{s64}
}

impl Sweep
{
    mtd clearMaxima()
    {
        .maxima.clear()
    }

    // It does not say what it leaves alone.
    mtd edge(id: u64)->*s64
        where result from .edges
        where id < .edges.count => ref .edges[id]

    mtd quietEdge(id: u64)->*s64
        where result from .edges
        where never writes
        where id < .edges.count => ref .edges[id]

    // Wrong: 'edge' runs between the view and its use.
    mtd isBefore(id, index: u64)->bool
        where id < .edges.count
        where index < .maxima.count
    {
        let maximum = ref .maxima[index]
        let edge    = deref .edge(id)
        return deref maximum <= edge     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: the maximum is read after the call.
    mtd isAfter(id, index: u64)->bool
        where id < .edges.count
        where index < .maxima.count
    {
        let edge = deref .edge(id)
        return .maxima[index] <= edge
    }

    // Right: the signature says that nothing ends.
    mtd isBeforeQuiet(id, index: u64)->bool
        where id < .edges.count
        where index < .maxima.count
    {
        let maximum = ref .maxima[index]
        let edge    = deref .quietEdge(id)
        return deref maximum <= edge
    }
}
