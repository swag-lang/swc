#global #[Swag.StrictSafety]
#global private
using Core

// Arrays inside arrays: the addresses that they have do not follow the product of their counts.

struct Line { texts: [2] string }

struct Page { lines: [9] Line }

struct Table0 { texts: [8] string }

struct Table1 { inner: [8] Table0 }

struct Table2 { inner: [8] Table1 }

struct Table3 { inner: [8] Table2 }

struct Table4 { inner: [8] Table3 }

struct Table5 { inner: [8] Table4 }

struct Table6 { inner: [8] Table5 }

struct Table7 { inner: [8] Table6 }

struct Holder
{
    #[Swag.View]
    all: Table7
}

// Right: the target shows what the source did.
func copiesAll(target: *Holder, source: *const Holder)
    where target keeps source
{
    target.all = source.all
}

// Right: a short array inside a long one.
func copiesAPage(target: *Page, source: *const Page)
    where target keeps source
{
    deref target = deref source
}

func readsAfter(page: *Page, index, item: u64)
{
    var name = String.from("a")
    var copy = deref page
    copy.lines[index].texts[item] = name.toString()
    name.clear()
    discard copy.lines[0].texts[1].count     // swc-expected-error {{strict_err_ended_view}}
}

public func copiesUnsaid(target: *Page, source: *const Page)
{
    deref target = deref source     // swc-expected-error {{strict_err_missing_clause}}
}
