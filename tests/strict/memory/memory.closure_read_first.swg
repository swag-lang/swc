#global #[Swag.StrictSafety]
#global private
using Core

// What the code read of a place before a closure came there does not hide the closure from the next call.

struct Bell
{
    #[Swag.View]
    onRing: maybe func||()
}

struct Tower
{
    left:  Bell
    right: Bell
}

struct Rope
{
    #[Swag.View]
    bell: *Bell
}

func nothing() {}

func bellOf(tower: *Tower, isLeft: bool)->*Bell
    where result from tower
{
    return isLeft ? ref tower.left : ref tower.right
}

func ropeOf(bell: *Bell)->Rope
    where result from bell
{
    return {bell}
}

func rings(bell: *Bell)
{
    bell.onRing!()
}

func pulls(rope: *Rope)
{
    rope.bell.onRing!()
}

func touchedChoice(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var left, right: Bell
    let one  = isLeft ? ref left : ref right
    discard one.onRing
    left.onRing = func|ref name|() { name.clear(); }
    one.onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func touchedChoiceGiven(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var left, right: Bell
    let one  = isLeft ? ref left : ref right
    discard one.onRing
    left.onRing = func|ref name|() { name.clear(); }
    rings(one)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func touchedResult(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var tower: Tower
    let one  = bellOf(ref tower, isLeft)
    discard one.onRing
    tower.left.onRing = func|ref name|() { name.clear(); }
    one.onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func touchedResultGiven(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var tower: Tower
    let one  = bellOf(ref tower, isLeft)
    discard one.onRing
    tower.left.onRing = func|ref name|() { name.clear(); }
    rings(one)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byTheWhole(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var tower: Tower
    discard tower.left.onRing
    let one = bellOf(ref tower, isLeft)
    one.onRing = func|ref name|() { name.clear(); }
    tower.left.onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byARope(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var tower: Tower
    var rope = ropeOf(bellOf(ref tower, isLeft))
    discard rope.bell.onRing
    tower.left.onRing = func|ref name|() { name.clear(); }
    pulls(ref rope)        // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func behindARope(isLeft: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var tower: Tower
    var rope = ropeOf(bellOf(ref tower, isLeft))
    discard tower.left.onRing
    rope.bell.onRing = func|ref name|() { name.clear(); }
    tower.left.onRing!()     // swc-expected-error {{strict_err_shared_argument}}
    discard text.count       // swc-expected-error {{strict_err_ended_view}}
}

func twoRopes(isLeft: bool)
{
    var name  = String.from("a")
    let text  = name.toString()
    var tower: Tower
    var rope  = ropeOf(bellOf(ref tower, isLeft))
    var other = ropeOf(ref tower.left)
    discard other.bell.onRing
    rope.bell.onRing = func|ref name|() { name.clear(); }
    pulls(ref other)       // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func copiedWhole()
{
    var name = String.from("a")
    let text = name.toString()
    var tower: Tower
    discard tower.right.onRing
    tower.left.onRing = func|ref name|() { name.clear(); }
    let other = tower
    other.left.onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ranBefore()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    rings(ref bell)
    discard text.count
    bell.onRing = func|ref name|() { name.clear(); }
}

func inALoop()
{
    var name = String.from("a")
    var bells: [4] Bell
    for i in 4
    {
        let text = name.toString()
        bells[i].onRing!()     // swc-expected-error {{strict_err_shared_argument}}
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
        bells[i].onRing = func|ref name|() { name.clear(); }
    }
}
