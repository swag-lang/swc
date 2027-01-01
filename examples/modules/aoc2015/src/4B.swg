/*
--- Part Two ---
Now find one that starts with six zeroes.
*/

#global #[Swag.StrictSafety]
using Core

internal var best: Swag.AtomicValue!{u64}

func day4B()
{
    #static if #cfg == "release"
    {
        if Swag.jit()
        {
            return
        }

        // Time.Stopwatch.scopeMeasure()
        // One lane per worker, each striding by the lane count so the whole search space is
        // covered exactly once. A lane stops as soon as another one has published a lower hit.
        let lanes = Math.max(1_u64, cast(u64, Swag.workerCount()))

        best.store(Swag.U64.Max)

        parallel for |lanes| lane in lanes
        {
            var index = lane
            var buffer: [16] u8
            day4InitBuffer(buffer)

            for
            {
                if best.load() < index
                {
                    break
                }

                let v = Hash.Md5.compute(day4BuildInput(buffer, index))
                if v[0] == 0 and v[1] == 0 and v[2] == 0
                {
                    var seen = best.load()
                    while index < seen
                    {
                        let former = best.compareExchange(seen, index)
                        if former == seen
                        {
                            break
                        }

                        seen = former
                    }
                    break
                }

                index += lanes
            }
        }

        Swag.assert(best.load() == 9962624)
    }
}
