#global #[Swag.StrictSafety]
#global private
using Core

// A function that only stores a closure does not run it. The closure runs where something calls it, whatever is between.

struct Bell
{
    #[Swag.View]
    onRing: maybe func||()
}

struct Peal
{
    all: Array!{func||()}
}

func stores(bell: *Bell, run: func||())
    where bell keeps run
{
    bell.onRing = run
}

func storesDeep(bell: *Bell, run: func||())
    where bell keeps run
{
    stores(bell, run)
}

func adds(peal: *Peal, run: func||())
    where peal keeps run
    where ends peal.all
{
    peal.all.add(run)
}

func runs(run: func||())
{
    run()
}

func runsDeep(run: func||())
{
    runs(run)
}

func storesAndRuns(bell: *Bell, run: func||())
    where bell keeps run
{
    bell.onRing = run
    run()
}

func rings(bell: *Bell)
{
    bell.onRing!()
}

func ringsUnknown(data: *void)
{
    cast(*Bell, data).onRing!()     // swc-expected-error {{strict_err_untrusted_operation}}
}

func ringsBehind(bell: *Bell)
{
    ringsUnknown(cast(*void, bell))
}

func apply(run: func(*Bell), bell: *Bell)
{
    run(bell)
}

func givesAFunction(bell: *Bell)
{
    apply(ref rings, bell)
}

func inATask(run: func||())
{
    var group: Swag.TaskGroup
    group.spawn(run)
}

func ranByTheCall()
{
    var name = String.from("a")
    let text = name.toString()
    runs(func|ref name|() { name.clear(); })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ranFurther()
{
    var name = String.from("a")
    let text = name.toString()
    runsDeep(func|ref name|() { name.clear(); })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ranAfterTheStore()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    storesAndRuns(ref bell, func|ref name|() { name.clear(); })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func storedThenRan()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    stores(ref bell, func|ref name|() { name.clear(); })
    rings(ref bell)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func storedThenCalled()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    storesDeep(ref bell, func|ref name|() { name.clear(); })
    bell.onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ranBehindAnUnknownAddress()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    stores(ref bell, func|ref name|() { name.clear(); })
    ringsBehind(ref bell)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ranByAFunction()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    stores(ref bell, func|ref name|() { name.clear(); })
    givesAFunction(ref bell)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ranByATask()
{
    var name = String.from("a")
    let text = name.toString()
    inATask(func|ref name|() { name.clear(); })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inALoop()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    for 3
    {
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
        rings(ref bell)
        stores(ref bell, func|ref name|() { name.clear(); })
    }
}

// ------------------------------------------------------------------------------------------------
// Right

func onlyStored()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    stores(ref bell, func|ref name|() { name.clear(); })
    discard text.count
}

func onlyStoredFurther()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    storesDeep(ref bell, func|ref name|() { name.clear(); })
    discard text.count
}

func onlyAdded()
{
    var name = String.from("a")
    let text = name.toString()
    var peal: Peal
    adds(ref peal, func|ref name|() { name.clear(); })
    peal.all.add(func|ref name|() { name.clear(); })
    discard text.count
}

func ranBefore()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    rings(ref bell)
    discard text.count
    stores(ref bell, func|ref name|() { name.clear(); })
}

func anotherRuns()
{
    var name = String.from("a")
    let text = name.toString()
    var bell, other: Bell
    stores(ref bell, func|ref name|() { name.clear(); })
    rings(ref other)
    discard text.count
}
