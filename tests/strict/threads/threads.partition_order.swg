#global #[Swag.StrictSafety]
#global private
using Core

// 'Swag.Parts' gives each turn a part of the storage, and 'Swag.Partition' an index of its own.

func fillsRows(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count()
    {
        for ref pixel in rows[index]
        {
            deref pixel = 1
        }
    }
}

func readsTheRowAbove(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count() - 1
    {
        let row = rows[index]
        row[0] = rows[index + 1][0]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func readsTheStorage(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows, pixels| index in rows.count()
    {
        let row = rows[index]
        row[0] = pixels[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheSameRow(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| 4
    {
        let row = rows[0]
        row[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesOneOfTwo(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count()
    {
        var row = rows[index]
        if index == 2 { row = rows[0] }
        row[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func withTwoOrders(order: [..] const u64)
{
    var values: [8] u32
    let first  = expect Swag.Partition.from(order)
    let second = expect Swag.Partition.from(order)
    parallel for |ref values, const first, const second| index in first.count()
    {
        values[first[index]]  = 1     // swc-expected-error@+0..+1 {{strict_err_shared_write}}
        values[second[index]] = 1
    }
}

func withAnIndexToo(order: [..] const u64)
{
    var values: [8] u32
    let parts = expect Swag.Partition.from(order)
    parallel for |ref values, const parts| index in parts.count()
    {
        values[parts[index] + index] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func withTheTable(order: [..] const u64)
{
    var values: [8] u32
    parallel for |ref values, order| index in order.count
    {
        values[order[index]] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func atTheSamePlace(order: [..] const u64)
{
    var values: [8] u32
    let parts = expect Swag.Partition.from(order)
    parallel for |ref values, const parts| parts.count()
    {
        values[parts[0]] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

// A type of the program that gives a part is no splitter: nothing tells that two turns have two parts.
struct Halves
{
    #[Swag.View]
    values: [..] u32
}

impl Halves
{
    mtd const at(index: u64)->[..] u32 => index == 0 ? .values : .values
}

func withAnotherSplitter(pixels: [..] u32)
{
    let halves = Halves{pixels}
    parallel for |halves| index in 2
    {
        halves.at(index)[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right: it reads another storage.
func copiesRows(pixels: [..] u32, source: [..] const u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows, source| index in rows.count()
    {
        let row = rows[index]
        row[0] = source[index]
    }
}

// Right: no index comes twice.
func throughATable(order: [..] const u64)
{
    var values: [8] u32
    let parts = expect Swag.Partition.from(order)
    parallel for |ref values, const parts| index in parts.count()
    {
        values[parts[index]] += 1
    }
}

func blocksThroughATable(order: [..] const u64)
{
    var values: [32] u32
    let parts = expect Swag.Partition.from(order)
    parallel for |ref values, const parts| index in parts.count()
    {
        for k in 4_u32
        {
            values[parts[index] * 4 + k] = cast(u32, k)
        }
    }
}

func givesAPartOfACopy(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| 4
    {
        let all = rows
        let row = all[0]     // swc-expected-error {{strict_err_shared_write}}
        row[0] = 1
    }
}

func fills(row: [..] u32, value: u32)
{
    for ref pixel in row
    {
        deref pixel = value
    }
}

func givesTheSamePart(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| 4
    {
        fills(rows[0], 1)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheNextPart(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count() - 1
    {
        fills(rows[index], 1)
        fills(rows[index + 1], 1)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheStorage(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows, pixels| index in rows.count()
    {
        fills(rows[index], 1)     // swc-expected-error {{strict_err_shared_write}}
        fills(pixels, 1)          // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right.
func givesItsPart(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count()
    {
        let row = rows[index]
        fills(row, 1)
        fills(rows[index], 2)
        row[0] = 3
    }
}

#[Swag.Trusted("The pointer goes further than the part.")]
func movesFromTheStorage(pixels: [..] u8, step: u64)
{
    let rows = Swag.partsOf(pixels, 4 * step)
    parallel for |rows, pixels, step| row in rows.count()
    {
        var pixel = rows[row].buffer
        if step > 2
        {
            pixel = pixels.buffer
        }

        for _ in 4
        {
            pixel[0] = 1     // swc-expected-error {{strict_err_shared_write}}
            pixel    += step
        }
    }
}

#[Swag.Trusted("The pointer goes from a part to another one.")]
func movesToAnotherPart(pixels: [..] u8, step: u64)
{
    let rows = Swag.partsOf(pixels, 4 * step)
    parallel for |rows| row in rows.count()
    {
        var pixel = rows[row].buffer
        for index in 4
        {
            pixel[0] = 1     // swc-expected-error {{strict_err_shared_write}}
            pixel    = rows[index].buffer
        }
    }
}

// Right.
#[Swag.Trusted("The pointer stays in the row.")]
func movesInItsPart(pixels: [..] u8, step: u64)
{
    let rows = Swag.partsOf(pixels, 4 * step)
    parallel for |rows, step| row in rows.count()
    {
        var pixel = rows[row].buffer
        for _ in 4
        {
            pixel[0] = 1
            pixel[1] = pixel[0]
            pixel    += step
        }
    }
}

func givesAPartOfEachEnd(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count()
    {
        fills(rows[index], 1)
        fills(rows.fromEnd(index), 1)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheLastPart(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| 4
    {
        fills(rows.fromEnd(0), 1)     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right.
func givesItsPartFromTheEnd(pixels: [..] u32, width: u64)
{
    let rows = Swag.partsOf(pixels, width)
    parallel for |rows| index in rows.count()
    {
        fills(rows.fromEnd(index), 1)
        rows.fromEnd(index)[0] = 2
    }
}
