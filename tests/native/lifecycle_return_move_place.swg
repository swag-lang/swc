#global private

// 'return #move place' gives away a place that outlives the return -- a field, a pointee -- so
// the place is reset and the value has one owner: one move, no copy, one drop in the end.

var PlaceCopies: s32
var PlaceMoves:  s32
var PlaceDrops:  s32

func resetPlaceCounters()
{
    PlaceCopies, PlaceMoves, PlaceDrops = 0
}

// Wider than a register, so it returns through caller storage and runs its hooks.
struct WidePlace
{
    data:  [16] u8
    value: s32
}

impl WidePlace
{
    mtd opPostCopy() { PlaceCopies += 1 }
    mtd opPostMove() { PlaceMoves += 1 }

    mtd opDrop()
    {
        if .value != 0
        {
            PlaceDrops += 1
        }
    }
}

// Fits a register, and still returns through caller storage because it has a hook.
struct NarrowPlace
{
    value: s32
}

impl NarrowPlace
{
    mtd opDrop()
    {
        if .value != 0
        {
            PlaceDrops += 1
        }
    }
}

struct PlaceHolder
{
    wide:   WidePlace
    narrow: NarrowPlace
}

impl PlaceHolder
{
    mtd takeWide()->WidePlace
    {
        return #move .wide
    }

    mtd takeWideExpression()->WidePlace => #move .wide

    mtd takeNarrow()->NarrowPlace
    {
        return #move .narrow
    }

    #[Swag.Inline]
    mtd takeWideInline()->WidePlace
    {
        return #move .wide
    }
}

func takePointee(source: *WidePlace)->WidePlace
{
    return #move deref source
}

#test
{
    resetPlaceCounters()
    scope
    {
        var holder = PlaceHolder{wide: WidePlace{value: 5}}
        let taken  = holder.takeWide()
        Swag.require(taken.value == 5 and holder.wide.value == 0)
        Swag.require(PlaceCopies == 0 and PlaceMoves == 1)
    }

    Swag.require(PlaceDrops == 1)
}

#test
{
    resetPlaceCounters()
    scope
    {
        var holder = PlaceHolder{wide: WidePlace{value: 6}}
        let taken  = holder.takeWideExpression()
        Swag.require(taken.value == 6 and holder.wide.value == 0)
        Swag.require(PlaceCopies == 0)
    }

    Swag.require(PlaceDrops == 1)
}

#test
{
    resetPlaceCounters()
    scope
    {
        var holder = PlaceHolder{narrow: NarrowPlace{value: 7}}
        let taken  = holder.takeNarrow()
        Swag.require(taken.value == 7 and holder.narrow.value == 0)
    }

    Swag.require(PlaceDrops == 1)
}

#test
{
    resetPlaceCounters()
    scope
    {
        var holder = PlaceHolder{wide: WidePlace{value: 8}}
        let taken  = holder.takeWideInline()
        Swag.require(taken.value == 8 and holder.wide.value == 0)
        Swag.require(PlaceCopies == 0)
    }

    Swag.require(PlaceDrops == 1)
}

#test
{
    resetPlaceCounters()
    scope
    {
        var source = WidePlace{value: 9}
        let taken  = takePointee(ref source)
        Swag.require(taken.value == 9 and source.value == 0)
        Swag.require(PlaceCopies == 0)
    }

    Swag.require(PlaceDrops == 1)
}

// A returned '#returntype' local already is the return storage: moving it hands the value over untouched.
func buildInPlace(value: s32)->WidePlace
{
    var result: #returntype
    result.value = value
    return #move result
}

#test
{
    resetPlaceCounters()
    scope
    {
        let built = buildInPlace(10)
        Swag.require(built.value == 10 and PlaceCopies == 0)
    }

    Swag.require(PlaceDrops == 1)
}

#[Swag.Inline]
func buildInPlaceInline(value: s32)->WidePlace
{
    var result: #returntype
    result.value = value
    return #move result
}

#test
{
    resetPlaceCounters()
    scope
    {
        let built = buildInPlaceInline(11)
        Swag.require(built.value == 11 and PlaceCopies == 0)
    }

    Swag.require(PlaceDrops == 1)
}

struct LocalOwner
{
    drops: *u32
}

impl LocalOwner
{
    mtd opDrop() { deref .drops += 1 }
}

#[Swag.NoInline]
func takeWholeLocal(drops: *u32)->LocalOwner
{
    var owner = LocalOwner{drops}
    return #move owner
}

#test
{
    var drops: u32
    scope
    {
        let owner = takeWholeLocal(ref drops)
        Swag.require(owner.drops == ref drops)
        Swag.require(drops == 0)
    }

    Swag.require(drops == 1)
}

#[Swag.NoInline]
func takeObservedPlace(observed: *s32)->WidePlace
{
    var place = WidePlace{value: 12}
    defer { deref observed = place.value }
    return #move place
}

#test
{
    resetPlaceCounters()
    var observed = -1
    scope
    {
        let taken = takeObservedPlace(ref observed)
        Swag.require(taken.value == 12 and observed == 0)
        Swag.require(PlaceDrops == 0)
    }
    Swag.require(PlaceCopies == 0 and PlaceDrops == 1)
}
