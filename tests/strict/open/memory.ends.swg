#global #[Swag.StrictSafety]
#global private
using Core

// A function that ends a place of its caller says it, and the caller believes it.

struct Pool
{
    names: Array!{String}
    hits:  Array!{u32}
}

impl Pool
{
    // Right.
    public mtd reset()
        where ends .names
    {
        .names.clear()
    }

    public mtd resetSilently()
    {
        .names.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    public mtd resetOther()
        where ends .hits
    {
        .names.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: the whole receiver contains the field.
    public mtd resetAll()
        where ends me
    {
        .names.clear()
        .hits.clear()
    }

    // Right: the call only changes a number.
    public mtd hit(index: u64)
    {
        .hits[index] += 1
    }
}

public func clearText(text: *String)
{
    text.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

public func replaceText(text: *String)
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
