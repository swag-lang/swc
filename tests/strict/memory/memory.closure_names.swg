#global #[Swag.StrictSafety]
#global private
using Core

// The closures of a place are searched again when the function gave it another name after a call.

struct Bell
{
    tag: u64
    #[Swag.View]
    onRing: maybe func||()
}

func ring(bell: *Bell)
{
    bell.onRing!()
}

struct Desk
{
    bell: Bell
    tag:  u64
}

func bellOf(desk: *Desk)->*Bell
    where result from desk.bell => ref desk.bell

func foundAfterACall()
{
    var name = String.from("a")
    let text = name.toString()
    var desk: Desk
    desk.bell.onRing = func||() {}
    desk.bell.onRing()
    let bell = bellOf(ref desk)
    bell.onRing = func|ref name|() { name.clear(); }
    ring(ref desk.bell)     // swc-expected-error {{strict_err_shared_argument}}
    discard text.count      // swc-expected-error {{strict_err_ended_view}}
}

func secondBell(isFirst: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var one: Bell
    var two: Bell
    var six: Bell
    let bell = isFirst ? ref one : ref two
    bell.onRing = func|ref name|() { name.clear(); }
    ring(ref two)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
    discard six.tag
}

func otherSecondBell(isFirst: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var one: Bell
    var two: Bell
    var six: Bell
    let bell = isFirst ? ref one : ref six
    bell.onRing = func|ref name|() { name.clear(); }
    ring(ref six)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
    discard two.tag
}

struct Clock
{
    tag: u64
    #[Swag.View]
    onTick: maybe func||()
}

func bellFor(clock: *Clock)->maybe *Bell
    where result from clock
{
    discard clock.tag
    return null
}

// Right: the bell is not in the clock, and does not have its closures.
func ringsShownBell()
{
    var name = String.from("a")
    let text = name.toString()
    var clock: Clock
    clock.onTick = func|ref name|() { name.clear(); }
    if let bell = bellFor(ref clock)
    {
        ring(bell)
        discard text.count
    }

    clock.onTick!()
}
