#global #[Swag.StrictSafety]
#global public
using Core

// What a public generic names is a field when an object is before the name. A variable with the name of a field is something else.

struct Timer
{
    name: String
}

// Right: 'eachOf' and 'twice' have variables with the names of these fields, which stay hidden.
struct Named
{
    private items: Array!{Timer}
    private one:   Array!{Timer}
}

func eachOf!{T}(items: [..] const T)->u64
{
    var count = 0_u64
    for ref one in items
    {
        discard one
        count += 1
    }

    return count
}

impl Named
{
    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})
        .one.add(Timer{String.from(name)})
    }
}

// Wrong: the field is after a dot.
struct Dotted
{
    private entries: Array!{Timer}
}

func lengthOf!{T}(list: *Dotted, entries: T)->u64
{
    discard entries
    return list.entries.count
}

impl Dotted
{
    mtd add(name: string)
    {
        .entries.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: 'with' says the object for the names after a dot.
struct Within
{
    private within: Array!{Timer}
}

func lengthWithin!{T}(list: *Within, value: T)->u64
{
    discard value
    with list
    {
        return .within.count
    }
}

impl Within
{
    mtd add(name: string)
    {
        .within.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: a field with 'using' lends the names of its type.
struct Lent
{
    private lent: Array!{Timer}
}

struct Around
{
    using inner: Lent
}

func lengthLent!{T}(around: *Around, value: T)->u64
{
    discard value
    return around.lent.count
}

impl Lent
{
    mtd add(name: string)
    {
        .lent.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: 'using' opens the object, so that the name alone is the field.
struct Opened
{
    private opened: Array!{Timer}
}

func lengthOpened!{T}(list: *Opened, value: T)->u64
{
    discard value
    using list
    return opened.count
}

impl Opened
{
    mtd add(name: string)
    {
        .opened.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: a pattern names the field too.
struct Matched
{
    #[Swag.Owns]
    private late matched: *u64
    size: u64
}

func timerOf!{T}(list: *Matched, value: T)->*u64
    where result from list
{
    discard value
    let {matched: timer, size: count} = deref list
    discard count
    return timer
}

impl Matched
{
    mtd opDrop()
        where ends .matched
    {
        Memory.delete(.matched)
    }

    mtd replaces()
    {
        Memory.delete(.matched)     // swc-expected-error {{strict_err_missing_clause}}
        .matched = Memory.new!{u64}()
    }
}

// Wrong: so does the name of an argument, which fills the field.
struct Filled
{
    #[Swag.View]
    private filled: maybe [..] Timer
    private listed: Array!{Timer}
}

func filledWith!{T}(value: T)->Filled
{
    discard value
    return Filled{listed: Array!{Timer}{}}
}

impl Filled
{
    mtd add(name: string)
    {
        .listed.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: the names of a mixin can be the ones of its caller, which can have opened the object.
struct Mixed
{
    private mixed: Array!{Timer}
}

#[Swag.Mixin]
func countMixed()
{
    discard mixed.count
}

impl Mixed
{
    mtd add(name: string)
    {
        .mixed.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}
