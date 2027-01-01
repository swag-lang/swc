#global #[Swag.StrictSafety]
#global public
#global namespace Threading

using Swag

// Runs the cells of a grid on several lanes, each cell after those that it depends on.
//
// A cell follows the one on its left, and the one above its right neighbor. So a cell can change what is just above it and
// on its left, as a filter over the edges of blocks does, while other lanes work further. The buffers that the cells change are split
// by [[Core.Threading.Wavefront.areasOf]].
//
// ```swag
// var values: [64] u32
// var front:  Threading.Wavefront
// front.init(columns: 4, rows: 4)
// let areas = front.areasOf(values, stride: 8, width: 2, height: 2, left: 1, above: 1)
// front.run(4, func|const areas|(cell)
// {
//     let area = areas[cell]
//     for y in area.count()
//     {
//         area[y][0] += 1
//     }
// })
// ```
#[Swag.NoCopy]
struct Wavefront
{
    private
    {
        columns, rows: u32
        next: AtomicValue!{u32}             // Next row to take.
        done: Array!{AtomicValue!{u32}}     // Cells done in each row.
    }
}

// The cell that a lane runs. Only [[Core.Threading.Wavefront.run]] makes one, and it lives as long as the work of the cell.
#[Swag.NoCopy]
struct WaveCell
{
    private
    {
        front: u64     // Identity of the wavefront, which is only compared.
        x, y:  u32
    }
}

// Splits a buffer into the areas of the cells of a wavefront. See [[Core.Threading.Wavefront.areasOf]].
struct WaveAreas!{T}
{
    private
    {
        front:         u64     // Address of the wavefront, which is only compared: the areas do not lead to it
        values:        [..] T
        stride:        u64
        width, height: u32
        left, above:   u32
    }
}

// The rows of a buffer that one cell can change.
struct WaveArea!{T}
{
    private
    {
        values: [..] T     // From the first element to the last one, with what other cells have between the rows
        stride: u64
        size:   u32     // Elements of a row
        rows:   u32
        left:   u32
        above:  u32
    }
}

impl Wavefront
{
    // Sets the size of the grid.
    mtd init(columns, rows: u32)
        where ends .done
    {
        .columns = columns
        .rows    = rows
        .done.clear()
        .done.resize(rows)
    }

    // Runs every cell on at most `lanes` threads, with the calling one, and returns when all are done. The work must not panic.
    //
    // A lane only ever waits for a row that another lane runs, so the cells end with any number of threads.
    mtd run(lanes: u32, work: func||(*const WaveCell))
        where lends me
        where lends work
    {
        if .columns == 0
        {
            return
        }

        .next.store(0)
        for ref done in .done
        {
            done.store(0)
        }

        let front   = cast(u64, me)
        let cells   = ref work
        let next    = ref .next
        let done    = .done.toSlice()
        let columns = .columns
        var jobs: TaskGroup
        defer jobs.wait()
        let count = Swag.min(lanes, .rows)
        for _ in count > 1 ? count - 1 : 0
        {
            jobs.spawn(func|front, cells, next, done, columns|() { runLane(front, cells, next, done, columns) })
        }

        runLane(front, cells, next, done, columns)
    }

    // A lane shares the atomic progress of the rows. It uses `front` only to identify its cells.
    private func runLane(front: u64,
                         work:    *const func||(*const WaveCell),
                         next:    *AtomicValue!{u32},
                         done:    [..] AtomicValue!{u32},
                         columns: u32)
    {
        for
        {
            let row = next.add(1)
            if row >= done.count
            {
                return
            }

            let completed = ref done[row]
            for column in columns
            {
                if row != 0
                {
                    waitFor(ref done[row - 1], Swag.min(column + 2, columns))
                }

                Swag.assert(completed.loadRelaxed() == column)
                let cell = WaveCell{front: front, x: column, y: row}
                (deref work)(ref cell)
                completed.storeRelease(column + 1)
            }
        }
    }

    // Splits `values`, in rows of `stride` elements, into areas of `width` by `height` elements, one for each cell.
    //
    // The area of a cell also has the `left` columns and the `above` rows before it, which other cells have too, but never at
    // the same time. Panics when it would reach further than the cells beside it.
    mtd const areasOf!{T}(values: [..] T, stride: u64, width, height, left, above: u32)->WaveAreas!{T}
        where result from values
    {
        if width == 0 or height == 0 or left > width or above > height or stride == 0
        {
            Swag.panic("an area has a size, and never reaches further than the cells beside it", #curlocation)
        }

        return {front: cast(u64, me), values: values, stride: stride, width: width, height: height, left: left, above: above}
    }
}

private func waitFor(done: *const AtomicValue!{u32}, needed: u32)
{
    const Spins = 4096_u32
    var spins = 0_u32
    while done.loadAcquire() < needed
    {
        spins += 1
        if spins == Spins
        {
            Thread.yield()
            spins = 0
        }
    }
}

impl WaveCell
{
    // Returns the column of the cell.
    mtd const column()->u32 => .x

    // Returns the row of the cell.
    mtd const row()->u32 => .y
}

impl WaveAreas
{
    // Returns the area of a cell, which is empty when the buffer ends before it. Panics with a cell of another wavefront.
    //
    // The area belongs to the cell until the end of its work: nothing can keep it further.
    mtd const opIndex(cell: *const WaveCell)->WaveArea!{T}
        where result from me
    {
        if cell.front != .front
        {
            Swag.panic("the cell belongs to another wavefront", #curlocation)
        }

        let left  = cell.x == 0 ? 0 : .left
        let above = cell.y == 0 ? 0 : .above
        let x     = cast(u64, cell.x) * .width - left
        let y     = cast(u64, cell.y) * .height - above
        let lines = .values.count / .stride
        if x >= .stride or y >= lines
        {
            return {values: .values[until 0]}
        }

        let size  = cast(u32, Swag.min(cast(u64, .width) + left, .stride - x))
        let rows  = cast(u32, Swag.min(cast(u64, .height) + above, lines - y))
        let first = y * .stride + x
        return {values: .values[first until first + (rows - 1) * .stride + size],
                stride: .stride,
                size: size,
                rows: rows,
                left: left,
                above: above}
    }
}

impl WaveArea
{
    // Returns the number of rows, with those above the cell.
    mtd const count()->u64 => .rows

    // Returns the number of rows, for `#countof` and a loop.
    mtd const opCount()->u64 => .rows

    // Returns the row `index`, with the columns on the left of the cell. Panics when there is none.
    mtd const opIndex(index: u64)->[..] T
        where result from me
    {
        if index >= .rows
        {
            Swag.panic("the area has no row with this index", #curlocation)
        }

        let first = index * .stride
        return .values[first until first + .size]
    }

    // Returns the number of columns on the left of the cell: none in the first column.
    mtd const columnsBefore()->u32 => .left

    // Returns the number of rows above the cell: none in the first row.
    mtd const rowsAbove()->u32 => .above
}
