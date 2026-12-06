#global private

// Macro receivers whose expression contains an INDEX through a user struct
// (opIndexPtr lowering): the per-elided-use clone of the receiver expression
// must re-lower the index when re-analyzed inside the macro expansion.
// Mirrors tagbin.swg `for ref sf in .shapes[shapeId].fields`.
struct Rack!{T}
{
    count:  u64
    buffer: maybe [*] T
}

impl Rack
{
    mtd set(items: [..] T)
    {
        .buffer = items.buffer
        .count  = items.count
    }

    mtd const opIndexPtr(index: u64)->*const T
    {
        let buffer = unwrap .buffer
        return buffer + index
    }

    mtd opIndexPtr(index: u64)->*T
    {
        let buffer = unwrap .buffer
        return buffer + index
    }

    #[Swag.Macro]
    func opVisit!{ptr: bool}(const me, stmt: #code(item, index: u64))
    {
        if not .count
        {
            return
        }
        let buffer = unwrap .buffer

        var scan = buffer - 1
        for idx in .count
        {
            scan += 1
            let visitIdx = idx

            #static if ptr
            {
                #inject(stmt, item = cast(*T, scan), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = scan[0], index = visitIdx)
            }
        }
    }
}

struct Crate
{
    cratePad: u64 = 0xCCCC
    inner:    Rack!{u64}
}

struct Depot
{
    depotPad: u64 = 0xDDDD
    racks:    Rack!{Rack!{u64}}
    crates:   Rack!{Crate}
}

impl Depot
{
    // Receiver with a trailing index: `.racks[i]` is itself the visited value. Keep the method
    // inline in every build configuration so the macro expands below an ordinary inline payload.
    #[Swag.Inline]
    mtd const sumRack(i: u64)->u64
    {
        var sum: u64
        for v in .racks[i]
        {
            sum += v
        }
        return sum
    }

    // Receiver with an index in the middle of the chain, like tagbin's
    // `.shapes[shapeId].fields`.
    mtd const sumCrate(i: u64)->u64
    {
        var sum: u64
        for v in .crates[i].inner
        {
            sum += v
        }
        return sum
    }

    mtd scaleCrate(i, k: u64)
    {
        for ref v in .crates[i].inner
        {
            deref v *= k
        }
    }
}

#test
{
    var values: [3] u64 = [1, 2, 4]
    var more:   [2] u64 = [10, 20]

    var rackA: Rack!{u64}
    rackA.set(values)
    var rackB: Rack!{u64}
    rackB.set(more)
    var pair: [2] Rack!{u64} = [rackA, rackB]

    var crateA: Crate
    crateA.inner.set(values)
    var crateB: Crate
    crateB.inner.set(more)
    var crates: [2] Crate = [crateA, crateB]

    var depot: Depot
    depot.racks.set(pair)
    depot.crates.set(crates)

    Swag.require(depot.sumRack(0) == 7)
    Swag.require(depot.sumRack(1) == 30)
    Swag.require(depot.sumCrate(0) == 7)
    Swag.require(depot.sumCrate(1) == 30)
    depot.scaleCrate(0, 10)
    Swag.require(depot.sumCrate(0) == 70)
}
