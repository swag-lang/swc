#global #[Swag.StrictSafety]
#global private

using Core

// A struct that starts with a value of another one is what an address of this other one can show only when it extends it with
// `using`: a cast goes back to it then. Any other struct of the program tells nothing of an address.

struct FirstPoint { x, y: s32 }

struct FirstLine
{
    points: Array!{FirstPoint}
}

impl FirstLine
{
    mtd flatten()
        where ends .points
    {
        .points.add(FirstPoint{1, 2})
    }
}

struct FirstPaths
{
    #[Swag.Owns]
    paths: Array!{*FirstLine}
}

impl FirstPaths
{
    mtd opDrop()
        where ends .paths
        where drops FirstLine
    {
        while not .paths.isEmpty()
        {
            Memory.delete(.paths.popBack())
        }
    }
}

// It starts with a point, and has paths behind it.
struct FirstPicture
{
    size:  FirstPoint
    lines: FirstPaths
}

// The lines are still there when their points are not.
func flattensAll(list: *FirstPaths, points: *Array!{FirstPoint})
    where ends points
    where ends any FirstLine.points
{
    let paths = list.paths.toSlice()
    for i in paths.count
    {
        paths[i].flatten()
        points.add(FirstPoint{3, 4})
    }
}

func readsAfter(list: *FirstPaths)->s32
    where ends any FirstLine.points
{
    let paths = list.paths.toSlice()
    var total: s32
    for i in paths.count
    {
        let points = paths[i].points.toSlice()
        paths[i].flatten()
        total += points[0].x     // swc-expected-error {{strict_err_ended_view}}
    }

    return total
}
