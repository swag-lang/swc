#global #[Swag.StrictSafety]
#global private

// 'Swag.rectsOf' gives rectangles that it checked. A turn writes the one with its index, and a range of them can be given to a task.

func fills(rect: Swag.Tile!{u32})
{
    if rect.count()
    {
        let row = rect[0]
        row[0] = 1
    }
}

func fillsRun(run: Swag.RectRun!{u32})
{
    for index in run.count()
    {
        fills(run[index])
    }
}

func writesTheSameRect(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    parallel for |const rects| rects.count()
    {
        fills(rects[0])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesARowOfTheSameRect(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    parallel for |const rects| index in 4
    {
        let rect = rects[1]
        let row  = rect[index]
        row[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func checksTheSameValuesTwice(pixels: [..] u32, places, others: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    let more  = try Swag.rectsOf(pixels, 16, others)
    parallel for |const rects, const more| index in rects.count()
    {
        fills(rects[index])     // swc-expected-error {{strict_err_shared_write}}
        fills(more[index])      // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheValuesToo(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    parallel for |const rects, pixels| index in rects.count()
    {
        fills(rects[index])     // swc-expected-error {{strict_err_shared_write}}
        pixels[index] = 2       // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheRunTwice(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    var runs  = rects.runs(2)
    let run   = runs.take()
    var group: Swag.TaskGroup
    group.spawn(func|const run|() { fillsRun(run); })
    group.spawn(func|const run|() { fillsRun(run); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func takesFromTwoRuns(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    var runs  = rects.runs(2)
    var other = rects.runs(2)
    let a     = runs.take()
    let b     = other.take()
    var group: Swag.TaskGroup
    group.spawn(func|const a|() { fillsRun(a); })
    group.spawn(func|const b|() { fillsRun(b); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func writesARectMeanwhile(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    var runs  = rects.runs(2)
    let run   = runs.take()
    var group: Swag.TaskGroup
    group.spawn(func|const run|() { fillsRun(run); })
    let rect = rects[0]     // swc-expected-error {{strict_err_lent_storage}}
    fills(rect)             // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right. Each turn has a rectangle.
func fillsEach(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    parallel for |const rects| index in rects.count()
    {
        let rect = rects[index]
        for y in rect.count()
        {
            rect[y][0] = cast(u32, index)
        }
    }
}

// Right.
func givesEach(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    parallel for |const rects| index in rects.count()
    {
        fills(rects[index])
    }
}

// Right. Each task has a run, and the function keeps the last one.
func takesEach(pixels: [..] u32, places: [..] const Swag.Rect2) fail
{
    let rects = try Swag.rectsOf(pixels, 16, places)
    if rects.count() == 0
    {
        return
    }

    var runs = rects.runs(4)
    var group: Swag.TaskGroup
    for 1 until runs.count()
    {
        let run = runs.take()
        group.spawn(func|run|() { fillsRun(run); })
    }

    fillsRun(runs.take())
    try group.join()
}
