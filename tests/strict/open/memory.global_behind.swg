#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: the clause says that a global variable keeps a parameter, and the body stores the parameter in an object that the
// variable shows. The caller looks in the variable alone, and finds nothing.

struct Leaf
{
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Desk
{
    #[Swag.View]
    last:  maybe *Note
    count: u64
}

var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Desk: Desk

internal func setGlobal(leaf: *const Leaf)
    where g_Desk keeps leaf
{
    Swag.scopedLock(ref g_Lock)
    let note = g_Desk.last
    if note
    {
        note.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The harm: the local goes in the global variable.
func keepsALocal()
{
    var leaf: Leaf
    leaf.count = 1
    setGlobal(ref leaf)
}

// Refused today: the desk is a parameter.
internal func setGiven(desk: *Desk, leaf: *const Leaf)
    where desk keeps leaf
{
    let note = desk.last
    if note
    {
        note.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}
