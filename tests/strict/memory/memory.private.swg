#global #[Swag.StrictSafety]
#global public
using Core

// A private function has no clause: its callers know what its body does. A one says it.

struct Cache
{
    public text: String
}

private func reset(cache: *Cache)
{
    cache.text.clear()
}

private func resetDeep(cache: *Cache)
{
    reset(cache)
}

private func pick(left, right: string)->string => left.count ? left : right

private func heldAcross(cache: *Cache)
{
    let text = cache.text.toString()
    resetDeep(cache)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func shownByAPrivateResult()
{
    var left  = String.from("a")
    let found = pick("b", left.toString())
    left.clear()
    discard found.count     // swc-expected-error {{strict_err_ended_view}}
}

func resetForAll(cache: *Cache)
{
    resetDeep(cache)     // swc-expected-error {{strict_err_missing_clause}}
}

// Right.
func resetSaid(cache: *Cache)
    where ends cache.text
{
    resetDeep(cache)
}

private func circleStart(cache: *Cache, depth: u32)     // swc-expected-error@+0..+20 {{strict_err_missing_clause}}
{
    if depth
    {
        circleEnd(cache, depth - 1)
    }
}

private func circleEnd(cache: *Cache, depth: u32)
{
    cache.text.clear()
    circleStart(cache, depth)
}

// The same when nothing outside can see the field: the function that others call owes nothing.
struct HiddenCache
{
    text: String
}

private func resetHidden(cache: *HiddenCache)
{
    cache.text.clear()
}

private func hiddenHeldAcross(cache: *HiddenCache)
{
    let text = cache.text.toString()
    resetHidden(cache)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right.
func resetHiddenForAll(cache: *HiddenCache)
{
    resetHidden(cache)
}
