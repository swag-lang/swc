#global #[Swag.StrictSafety]
#global public
using Core

// A function that ends a place of its caller says it, and the caller believes it.

struct Pool
{
    public names: Array!{String}
    public hits:  Array!{u32}
}

impl Pool
{
    // Right.
    mtd reset()
        where ends .names
    {
        .names.clear()
    }

    mtd resetSilently()
    {
        .names.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd resetOther()
        where ends .hits
    {
        .names.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: the whole receiver contains the field.
    mtd resetAll()
        where ends me
    {
        .names.clear()
        .hits.clear()
    }

    // Right: the call only changes a number.
    mtd hit(index: u64)
    {
        .hits[index] += 1
    }
}

func clearText(text: *String)
{
    text.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

func replaceText(text: *String)
{
    deref text = String.from("b")     // swc-expected-error {{strict_err_missing_clause}}
}

func callerOfReset()
{
    var pool: Pool
    pool.names.add(String.from("a"))
    let name = pool.names[0].toString()
    pool.reset()
    discard name.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the other field stays.
func callerOfOther()
{
    var pool: Pool
    pool.hits.add(0)
    let hit = ref pool.hits[0]
    pool.reset()
    deref hit += 1
}

// Right: the call ends nothing.
func callerOfHit()
{
    var pool: Pool
    pool.names.add(String.from("a"))
    pool.hits.add(0)
    let name = pool.names[0].toString()
    pool.hit(0)
    discard name.count
}

// The same with fields that nothing outside can see: no clause is owed, and a call that can end them ends their views.
struct HiddenPool
{
    names: Array!{String}
}

impl HiddenPool
{
    // Right.
    mtd resetSilently()
    {
        .names.clear()
    }

    mtd hit()
    {
    }

    mtd resetWhileHeld()
    {
        let name = .names[0].toString()
        .resetSilently()
        discard name.count     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong too: 'hit' does not say that it ends nothing.
    mtd hitWhileHeld()
    {
        let name = .names[0].toString()
        .hit()
        discard name.count     // swc-expected-error {{strict_err_ended_view}}
    }
}
