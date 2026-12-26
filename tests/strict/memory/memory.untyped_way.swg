#global #[Swag.StrictSafety]
#global private
using Core

// The object behind an address without a type is written through the result of a call. The variable that has this object shows what was put
// there.

struct Leaf
{
    items: Array!{u64}
}

struct Two
{
    #[Swag.View]
    left: *Leaf
    #[Swag.View]
    right: *Leaf
}

struct Unknown
{
    #[Swag.View]
    data: maybe *void
    #[Swag.View]
    more: maybe *void
}

struct TopUnknown
{
    #[Swag.View]
    left: *Unknown
    #[Swag.View]
    right: *Unknown
}

func unknownOf(top: *TopUnknown)->*Unknown
    where result from top => top.left

func dataOf(top: *Unknown)->maybe *void
    where result from top => top.data

#[Swag.Trusted("The caller gives the address of a 'Two'.")]
func twoBehind(data: *void)->*Two
    where result from data => cast(*Two, data)

func writtenBehindAnUntypedAddress()
{
    var leaf    = Leaf{}
    var other   = Leaf{}
    var two     = Two{ref leaf, ref leaf}
    var unknown = Unknown{ref two, ref two}
    var top     = TopUnknown{ref unknown, ref unknown}
    twoBehind(unwrap dataOf(unknownOf(ref top))).left = ref other
    let view = two.left.items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}
