#global namespace Usd

using Core, Core.Math

// Values that are each a weighted sum of others: a sparse matrix, stored row by row.
//
// A source at or beyond `inputCount` is an earlier row of the result, so that a long sum that
// several rows share is written once.
struct Stencils
{
    inputCount: u64
    starts:     Array!{u32}     // First term of each row, then the number of terms.
    sources:    Array!{u32}
    weights:    Array!{f32}
}

impl Stencils
{
    func create(inputCount, rowCount: u64)->Stencils
    {
        var result: #returntype
        result.inputCount = inputCount
        result.starts.reserve(rowCount + 1)
        result.starts.add(0)
        return result
    }

    mtd const rowCount()->u64 => .starts.count - 1

    // Adds a term to the row being written.
    #[Swag.Inline]
    mtd add(source: u64, weight: f32)
    {
        .sources.add(cast(u32, source))
        .weights.add(weight)
    }

    mtd endRow() { .starts.add(cast(u32, .sources.count)) }

    // Returns the rows of `values`, which holds `width` numbers per input.
    mtd const apply(values: [..] const f32, width: u64)->Array!{f32}
    {
        var result: #returntype
        let inputs = .inputCount * width
        result.resize(.rowCount() * width)
        for row in .rowCount()
        {
            let target = row * width
            for term in .starts[row] until .starts[row + 1]
            {
                let weight = .weights[term]
                let source = cast(u64, .sources[term]) * width
                if source < inputs
                {
                    for lane in width
                    {
                        result[target + lane] += values[source + lane] * weight
                    }

                    continue
                }

                for lane in width
                {
                    result[target + lane] += result[source - inputs + lane] * weight
                }
            }
        }

        return result
    }

    // Returns the vectors that the rows make of `vectors`.
    mtd const applyVectors(vectors: [..] const Vector3)->Array!{Vector3}
    {
        let numbers = Swag.makeSlice(cast([*] const f32, vectors.buffer), vectors.count * 3)
        let rows    = .apply(numbers, 3)
        var result: Array!{Vector3}
        result.add(Swag.makeSlice(cast([*] const Vector3, rows.storage()), rows.count / 3))
        return result
    }
}
