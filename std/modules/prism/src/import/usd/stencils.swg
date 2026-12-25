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

    private
    {
        sharedEnd:    u64     // Rows from this one on are the source of no other.
        firstSharing: u64 = Swag.U64.Max     // First row that has another as a source.
    }
}

// Rows computed together by one task at least.
private const TaskRows = 4096_u64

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
        where ends .sources
        where ends .weights
    {
        if source >= .inputCount
        {
            .sharedEnd    = Math.max(.sharedEnd, source - .inputCount + 1)
            .firstSharing = Math.min(.firstSharing, .rowCount())
        }

        .sources.add(cast(u32, source))
        .weights.add(weight)
    }

    mtd endRow()
        where ends .starts
    {
        .starts.add(cast(u32, .sources.count))
    }

    // Returns the rows of `values`, which holds `width` numbers per input.
    mtd const apply(values: [..] const f32, width: u64)->Array!{f32}
    {
        var result: #returntype
        let count = .rowCount()
        result.resize(count * width)
        let output = result.toSlice()
        if .firstSharing != Swag.U64.Max and .sharedEnd > .firstSharing
        {
            .applyRows(0, count, values, width, output)
            return result
        }

        // The rows that others need come before every one that needs them.
        let split = Math.min(.firstSharing, count)
        .applyRange(0, split, values, width, output)
        .applyRange(split, count, values, width, output)
        return result
    }

    // Computes the rows from `first` until `end`, which do not depend on one another, in parallel.
    private mtd const applyRange(first, end: u64, values: [..] const f32, width: u64, output: [..] f32)
    {
        let self = me
        parallel for |self, first, end, values, width, output| task in (end - first + TaskRows - 1) / TaskRows
        {
            let start = first + task * TaskRows
            self.applyRows(start, Math.min(start + TaskRows, end), values, width, output)
        }
    }

    // Computes the rows from `first` until `end`, in order, into `output`, which holds them all and
    // starts at zero.
    private mtd const applyRows(first, end: u64, values: [..] const f32, width: u64, output: [..] f32)
    {
        let sources = .sources.toSlice()
        let weights = .weights.toSlice()
        for row in first until end
        {
            let target = output[row * width until (row + 1) * width]
            for term in .starts[row] until .starts[row + 1]
            {
                let weight = weights[term]
                let source = cast(u64, sources[term])
                let from   = source < .inputCount ?
                             pointerAt!{f32}(values, source * width, width) :
                             pointerAt!{f32}(output, (source - .inputCount) * width, width)
                if width == 3
                {
                    target[0] += from[0] * weight
                    target[1] += from[1] * weight
                    target[2] += from[2] * weight
                    continue
                }

                for lane in width
                {
                    target[lane] += from[lane] * weight
                }
            }
        }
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
