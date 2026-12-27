#global #[Swag.StrictSafety]
#global private

// Splitters in an array, or a copy of one: the turn says which one it reads, and not only the index of the part.

struct Lane
{
    #[Swag.View]
    tiles: [2] Swag.Tile!{u32}
}

func work(lane: *const Lane)
{
    let tile = lane.tiles[1]
    tile[0][0] = 3
}

func givesOneTileOfAnArray(a, b: [..] u32)
{
    let sets = [Swag.tilesOf(a, 16, 4, 4), Swag.tilesOf(b, 16, 4, 4)]
    parallel for |const sets| index in 4
    {
        let lane = Lane{[sets[0][index], sets[1][0]]}
        work(ref lane)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTilesOfAnySplitter(a, b: [..] u32, which: u64)
{
    let sets = [Swag.tilesOf(a, 16, 4, 4), Swag.tilesOf(b, 16, 4, 4)]
    parallel for |const sets, which| index in 4
    {
        let lane = Lane{[sets[0][index], sets[which & 1][index]]}
        work(ref lane)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesOneTileOfACopy(a, b: [..] u32)
{
    let first = Swag.tilesOf(a, 16, 4, 4)
    let tiles = Swag.tilesOf(b, 16, 4, 4)
    parallel for |const first, const tiles| index in 4
    {
        let copy = tiles     // swc-expected-error {{strict_err_shared_write}}
        let lane = Lane{[first[index], copy[0]]}
        work(ref lane)
    }
}

// Right. The splitters have a name each.
func givesItsTiles(a, b: [..] u32)
{
    let first  = Swag.tilesOf(a, 16, 4, 4)
    let second = Swag.tilesOf(b, 16, 4, 4)
    parallel for |const first, const second| index in 4
    {
        let lane = Lane{[first[index], second[index]]}
        work(ref lane)
    }
}
