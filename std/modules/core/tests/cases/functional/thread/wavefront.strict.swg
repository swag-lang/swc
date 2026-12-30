#global #[Swag.StrictSafety]
#global private

using Swag

// Strict code gives the areas to the lanes beside the wavefront. Only the choice of the area is trusted.
func smooth(values: [..] u32, lanes: u32)
{
    var front: Threading.Wavefront
    front.init(columns: 4, rows: 4)
    let areas = front.areasOf(values, stride: 8, width: 2, height: 2, left: 1, above: 1)
    front.run(lanes, func|const areas|(cell)
    {
        #[Swag.Trusted("The areas of the cells that run at the same time never meet")]
        {
            let area = areas[cell]
            for y in area.count()
            {
                let row = area[y]
                for x in row.count
                {
                    row[x] += 1
                }
            }
        }
    })
}

#test
{
    var values: [64] u32
    smooth(values, lanes: 3)

    // A value is in its own cell, and in the one on its right, the one below or both when it is on their edge.
    for value, i in values
    {
        let x      = i % 8
        let y      = i / 8
        let across = x % 2 == 1 and x != 7 ? 2_u32 : 1
        let down   = y % 2 == 1 and y != 7 ? 2_u32 : 1
        Swag.require(value == across * down)
    }
}
