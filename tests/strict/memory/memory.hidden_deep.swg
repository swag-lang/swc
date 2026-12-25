#global #[Swag.StrictSafety]
#global private
using Core

// The hidden storage is nested deeper than any limit that a search could have.
struct Line
{
    text: String
}

struct S0
{
    private lines: Array!{Line}
}

struct S1
{
    private inner: S0
}

struct S2
{
    private inner: S1
}

struct S3
{
    private inner: S2
}

struct S4
{
    private inner: S3
}

struct S5
{
    private inner: S4
}

struct S6
{
    private inner: S5
}

struct S7
{
    private inner: S6
}

struct S8
{
    private inner: S7
}

struct Holder
{
    private inner: S8
}

impl Holder
{
    mtd empty()
    {
        .inner.inner.inner.inner.inner.inner.inner.inner.inner.lines.clear()
    }

    mtd readsAfter()->u64
    {
        let line = ref .inner.inner.inner.inner.inner.inner.inner.inner.inner.lines[0]
        .empty()
        return line.text.length     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: the view is taken after the call.
    mtd readsLater()->u64
    {
        .empty()
        let line = ref .inner.inner.inner.inner.inner.inner.inner.inner.inner.lines[0]
        return line.text.length
    }
}
