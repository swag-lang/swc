#global #[Swag.StrictSafety]
#global private

// `take` never gives the same lane of a 'Swag.Lanes' twice, so that each task has one of its own. Whatever else reaches the storage is
// refused until the 'join': a copy of the splitter, another splitter, a lane by its number, a lane that was given before.

struct Two
{
    #[Swag.View]
    a: [..] u32
    #[Swag.View]
    b: [..] u32
}

func swapped(a, b: *[..] u32)
{
    let c = deref a
    deref a = deref b
    deref b = c
}

func fills(values: [..] u32) { values[0] = 1; }

func first(values: [..] u32)->[..] u32 => values[until 1]

func givesItTwice(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let lane  = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|lane|() { lane[0] = 1; })
    group.spawn(func|lane|() { lane[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func givesItToEachTask(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let lane  = lanes.take()
    var group: Swag.TaskGroup
    for 2 { group.spawn(func|lane|() { lane[0] = 1; }); }     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func takesFromACopy(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    var other = lanes
    let a     = lanes.take()
    let b     = other.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    group.spawn(func|b|() { b[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func splitsItForTwoGroups(pixels: [..] u32)
{
    var lanes  = Swag.lanesOf(pixels, 8, 2)
    var others = Swag.lanesOf(pixels, 8, 2)
    let a      = lanes.take()
    let b      = others.take()
    var group, second: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    second.spawn(func|b|() { b[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
    catch second.join()
}

func splitsItAgainEachTime(pixels: [..] u32)
{
    var group: Swag.TaskGroup
    for 2
    {
        var lanes = Swag.lanesOf(pixels, 8, 2)     // swc-expected-error {{strict_err_lent_storage}}
        let a     = lanes.take()     // swc-expected-error {{strict_err_lent_storage}}
        group.spawn(func|a|() { a[0] = 1; })       // swc-expected-error {{strict_err_escaping_view}} {{strict_err_shared_write}}
    }
    catch group.join()
}

func takesAndNames(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let a     = lanes.take()
    let b     = lanes[0]
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    b[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func exchangesTwo(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    var a     = lanes.take()
    var b     = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|b|() { b[0] = 1; })
    swapped(ref a, ref b)     // swc-expected-error {{strict_err_lent_storage}}
    a[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func keepsTheOneBefore(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var old   = lanes.take()
    var group: Swag.TaskGroup
    for 3
    {
        let lane = lanes.take()
        group.spawn(func|old|() { old[0] = 1; })       // swc-expected-error {{strict_err_shared_write}}
        group.spawn(func|lane|() { lane[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
        old = lane
    }
    catch group.join()
}

func takesSometimes(pixels: [..] u32, isNew: bool)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var lane  = lanes.take()
    var group: Swag.TaskGroup
    for 3
    {
        if isNew { lane = lanes.take(); }
        group.spawn(func|lane|() { lane[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    }
    catch group.join()
}

func readsTheStorage(pixels: [..] u32)->u32
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let a     = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    let x = pixels[0]     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
    return x
}

func splitsItInTheSameVariable(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let a     = lanes.take()
    lanes = Swag.lanesOf(pixels, 8, 2)
    let b = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    group.spawn(func|b|() { b[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func takesInATurn(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    parallel for |ref lanes| 2
    {
        lanes.take()[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func readsTheNextLane(pixels: [..] u32)
{
    let lanes = Swag.lanesOf(pixels, 8, 4)
    parallel for |lanes| i in lanes.count() - 1
    {
        lanes[i][0] = lanes[i + 1][0]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheFirstLane(pixels: [..] u32)
{
    let lanes = Swag.lanesOf(pixels, 8, 4)
    parallel for |lanes| lanes.count()
    {
        lanes[0][0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func startsFromTheSameSplitter(pixels: [..] u32)
{
    let saved = Swag.lanesOf(pixels, 8, 4)
    var group: Swag.TaskGroup
    for 2
    {
        var lanes = saved
        let lane  = lanes.take()     // swc-expected-error {{strict_err_lent_storage}}
        group.spawn(func|lane|() { lane[0] = 1; })     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_shared_write}}
    }
    catch group.join()
}

func writesItToo(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let lane  = lanes.take()
    let same  = lane
    var group: Swag.TaskGroup
    group.spawn(func|lane|() { lane[0] = 1; })
    same[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func throughATable(pixels: [..] u32)
{
    let none:  [..] u32     = []
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var parts: [4] [..] u32 = [none, none, none, none]
    for i in 4 { parts[i] = lanes.take(); }
    let row  = parts[1]
    let row1 = parts[1]
    var group: Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    group.spawn(func|row1|() { row1[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func throughAStruct(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let two   = Two{a: lanes.take(), b: lanes.take()}
    let x     = two.a
    let y     = two.a
    var group: Swag.TaskGroup
    group.spawn(func|x|() { x[0] = 1; })
    group.spawn(func|y|() { y[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func givesAFieldToo(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let two   = Two{a: lanes.take(), b: lanes.take()}
    let x     = two.a
    var group: Swag.TaskGroup
    group.spawn(func|x|() { x[0] = 1; })
    fills(two.a)     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func splitsALane(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let a     = lanes.take()
    var inner = Swag.lanesOf(a, 8, 2)
    let b     = inner.take()
    var group: Swag.TaskGroup
    group.spawn(func|b|() { b[0] = 1; })
    a[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func takesAPartOfIt(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let a     = lanes.take()
    let b     = first(a)
    var group: Swag.TaskGroup
    group.spawn(func|b|() { b[0] = 1; })
    fills(a)     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func takesFromAParameter(lanes: *Swag.Lanes!{u32})
{
    let a = lanes.take()
    let b = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    group.spawn(func|b|() { b[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func throughAnAddress(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let p     = ref lanes
    let a     = p.take()
    deref p = Swag.lanesOf(pixels, 8, 4)
    let b = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    group.spawn(func|b|() { b[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func oneOfTwo(pixels: [..] u32, isFirst: bool)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let a     = lanes.take()
    let b     = lanes.take()
    let c     = isFirst ? a : b
    var group: Swag.TaskGroup
    group.spawn(func|c|() { c[0] = 1; })
    group.spawn(func|b|() { b[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func aLaneOrAll(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let a     = lanes.take()
    var c     = pixels
    if pixels.count > 100 { c = lanes.take(); }
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    group.spawn(func|c|() { c[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func ofAVariable()
{
    var values: [32] u32
    var lanes = Swag.lanesOf(values, 8, 4)
    let a     = lanes.take()
    var group:  Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    values[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func writesTheOneBefore(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var group: Swag.TaskGroup
    var last:  [..] u32 = []
    for 3
    {
        let lane = lanes.take()
        if last.count != 0 { last[0] = 1; }     // swc-expected-error {{strict_err_lent_storage}}
        group.spawn(func|lane|() { lane[0] = 1; })
        last = lane
    }
    catch group.join()
}

func twiceInATask(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let lane  = lanes.take()
    let same  = lane
    var group: Swag.TaskGroup
    group.spawn(func|lane, same|() { lane[0] = 1; same[0] = 1; })
    group.spawn(func|same|() { same[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func startsTwiceForOneLane(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var group: Swag.TaskGroup
    for i in 3
    {
        let lane = lanes.take()
        if i == 1 { continue; }
        for 2 { group.spawn(func|lane|() { lane[0] = 1; }); }     // swc-expected-error {{strict_err_shared_write}}
    }
    catch group.join()
}

func startsBeforeItTakes(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var lane  = lanes.take()
    var group: Swag.TaskGroup
    for i in 3
    {
        group.spawn(func|lane|() { lane[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
        if i == 1 { continue; }
        lane = lanes.take()
    }
    catch group.join()
}

// Right.
func takesOneEach(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    var group: Swag.TaskGroup
    for lanes.count()
    {
        let lane = lanes.take()
        group.spawn(func|lane|() { lane[0] = 1; })
    }

    catch group.join()
}

// Right.
func keepsTheFirst(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let mine  = lanes.take()
    var group: Swag.TaskGroup
    for i in 1 until lanes.count()
    {
        let lane = lanes.take()
        let y    = lanes.firstRow(i)
        group.spawn(func|lane, y|() { lane[0] = cast(u32, y); })
    }

    mine[0] = 2
    catch group.join()
}

// Right.
func takesTwo(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 2)
    let a     = lanes.take()
    let b     = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { a[0] = 1; })
    group.spawn(func|b|() { b[0] = 1; })
    catch group.join()
}

// Right.
func takesForTasksThatFail(pixels: [..] u32) fail
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let mine  = lanes.take()
    var group: Swag.TaskGroup
    for 1 until lanes.count()
    {
        let lane = lanes.take()
        group.spawn(func|lane|() fail { lane[0] = 1; })
    }

    mine[0] = 2
    try group.join()
}

// Right.
func givesEachTurnALane(pixels: [..] u32)
{
    let lanes = Swag.lanesOf(pixels, 8, 4)
    parallel for |lanes| i in lanes.count()
    {
        lanes[i][0] = cast(u32, lanes.firstRow(i))
    }
}

// Right.
func writesItsOwn(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let a     = lanes.take()
    let b     = lanes.take()
    var group: Swag.TaskGroup
    group.spawn(func|a|() { fills(a); })
    fills(b)
    catch group.join()
    pixels[0] = 1
}

// Right.
func keepsTheLastOne(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var group: Swag.TaskGroup
    var last:  [..] u32 = []
    for 3
    {
        let lane = lanes.take()
        group.spawn(func|lane|() { lane[0] = 1; })
        last = lane
    }
    catch group.join()
    last[0] = 1
}

// Right.
func skipsOneLane(pixels: [..] u32, skipped: u64)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var group: Swag.TaskGroup
    for i in lanes.count()
    {
        let lane = lanes.take()
        if i == skipped { continue; }
        group.spawn(func|lane|() { lane[0] = 1; })
    }
    catch group.join()
}

// Right.
func startsForSomeLanes(pixels: [..] u32, skipped: u64)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    var group: Swag.TaskGroup
    for i in lanes.count()
    {
        let lane = lanes.take()
        if i != skipped { group.spawn(func|lane|() { lane[0] = 1; }); }
    }
    catch group.join()
}

struct Held
{
    lane:  [..] u32
    first: u32
}

func fillsHeld(held: Held)
{
    for i in held.lane.count
    {
        let lane = held.lane
        lane[i] = held.first
    }
}

// Right. The function gives its own lane in a structure.
func givesAStruct(pixels: [..] u32)
{
    var lanes = Swag.lanesOf(pixels, 8, 4)
    let a     = lanes.take()
    let b     = Held{lane: lanes.take(), first: 1}
    var group: Swag.TaskGroup
    group.spawn(func|a|() { fills(a); })
    fillsHeld(b)
    catch group.join()
}
