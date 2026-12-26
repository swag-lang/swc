#global #[Swag.StrictSafety]
#global private
using Core

// The objects of the caller are read again by each function: a closure in one of them runs by another way to the same object.

struct Bell
{
    #[Swag.View]
    onRing: maybe func||()
}

struct Tower
{
    #[Swag.View]
    left: *Bell
    #[Swag.View]
    right: *Bell
}

struct Town
{
    #[Swag.View]
    tower: *Tower
}

func bellOf(tower: *Tower, isLeft: bool)->*Bell
    where result from tower
{
    return isLeft ? tower.left : tower.right
}

func bellIn(town: *Town, isLeft: bool)->*Bell
    where result from town
{
    return isLeft ? town.tower.left : town.tower.right
}

func rings(bell: *Bell) { bell.onRing!(); }
func ringsLeft(town: *Town) { town.tower.left.onRing!(); }
func storedBehind(tower: *Tower, name: *String, isLeft: bool)
    where tower keeps name
    where ends name
{
    let text = name.toString()
    bellOf(tower, isLeft).onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    tower.left.onRing!()     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count       // swc-expected-error {{strict_err_ended_view}}
}

func calledBehind(tower: *Tower, name: *String, isLeft: bool)
    where tower keeps name
    where ends name
{
    let text = name.toString()
    tower.left.onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    bellOf(tower, isLeft).onRing!()     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func storedBehindFar(town: *Town, name: *String, isLeft: bool)
    where town keeps name
    where ends name
{
    let text = name.toString()
    bellIn(town, isLeft).onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    town.tower.left.onRing!()     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count            // swc-expected-error {{strict_err_ended_view}}
}

func calledBehindFar(town: *Town, name: *String, isLeft: bool)
    where town keeps name
    where ends name
{
    let text = name.toString()
    town.tower.left.onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    bellIn(town, isLeft).onRing!()     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func twoResults(town: *Town, name: *String, isLeft: bool)
    where town keeps name
    where ends name
{
    let text  = name.toString()
    let one   = bellIn(town, isLeft)
    let other = bellIn(town, not isLeft)
    discard other.onRing
    one.onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    other.onRing!()        // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func givenBehind(town: *Town, name: *String, isLeft: bool)
    where town keeps name
    where ends name
{
    let text = name.toString()
    bellIn(town, isLeft).onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    ringsLeft(town)        // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func givenAPart(town: *Town, name: *String, isLeft: bool)
    where town keeps name
    where ends name
{
    let text = name.toString()
    bellIn(town, isLeft).onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    rings(town.tower.left)     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count         // swc-expected-error {{strict_err_ended_view}}
}

func namedByAWord(town: *Town, name: *String, isLeft: bool)
    where town keeps name
    where ends name
{
    let text  = name.toString()
    let tower = town.tower
    let left  = tower.left
    discard left.onRing
    bellIn(town, isLeft).onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    left.onRing!()         // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
