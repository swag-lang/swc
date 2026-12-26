#global #[Swag.StrictSafety]
#global private
using Core

// A function of a library runs the closures that a function it receives can reach.

struct Bell
{
    #[Swag.View]
    onRing: maybe func||()
}

#[Swag.Foreign("c", "qsort")]
func qsort(base: *void, count, size: u64, compare: func(*const void, *const void)->s32);

func ringRaw(one, other: *const void)->s32
{
    discard other
    cast(*const Bell, one).onRing!()     // swc-expected-error {{strict_err_untrusted_operation}}
    return 0
}

func sorts(bell: *Bell)
{
    #[Swag.Trusted("One bell is there")]
    {
        qsort(bell, 1, #sizeof(Bell), ref ringRaw)     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func byTheSystem()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    bell.onRing = func|ref name|() { name.clear(); }
    sorts(ref bell)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byTheSystemItself()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    bell.onRing = func|ref name|() { name.clear(); }
    #[Swag.Trusted("One bell is there")]
    {
        qsort(ref bell, 1, #sizeof(Bell), ref ringRaw)     // swc-expected-error {{strict_err_missing_clause}}
    }
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
