#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// One entry of an [[AliasTable]], as the shaders read it: 16 bytes.
struct AliasEntry
{
    threshold:   f32     // Keep the entry when the second random number is below this, else take its alias.
    other:       u32     // Entry taken otherwise.
    probability: f32     // Probability of choosing this entry: its weight over the sum of the weights.
    weight:      f32     // Weight the table was built from.
}

// Chooses an index with a probability proportional to its weight in constant time.
//
// Vose's method (1991): every entry holds the share of one n-th of the probability it keeps and
// the index that takes the rest, so drawing is one uniform index and one comparison. Lights are
// chosen this way by power, and the environment by radiance, both on the GPU, which reads the
// entries as built here. Each entry also carries its probability, which multiple importance
// sampling needs for a light reached by another strategy.
struct AliasTable
{
    entries: Array!{AliasEntry}
    total:   f64     // Sum of the weights.

    // Work lists of `build`, kept to allocate nothing when a table of the same size is rebuilt.
    small:  Array!{u32}
    large:  Array!{u32}
    scaled: Array!{f64}
}

impl AliasTable
{
    // Rebuilds the table from `weights`, which must not be negative. A table of zero total weight
    // chooses uniformly.
    mtd build(weights: [..] const f32)
        where ends .entries
        where ends .large
        where ends .scaled
        where ends .small
    {
        let count = weights.count
        .entries.resize(count)
        .total = 0
        for weight in weights
        {
            Swag.assert(weight >= 0, "a weight is negative")
            .total += weight
        }

        if not count
        {
            return
        }

        // Scaled weights average one: entries below one are filled from those above.
        let small  = ref .small
        let large  = ref .large
        let scaled = ref .scaled
        small.clear()
        large.clear()
        scaled.resize(count)
        for index in count
        {
            let weight = weights[index]
            scaled[index]   = .total > 0 ? weight * cast(f64, count) / .total : 1
            .entries[index] = {threshold: 1, other: cast(u32, index), probability: .total > 0 ? cast(f32, weight / .total) : 1 / cast(f32, count), weight: weight}
            if scaled[index] < 1
            {
                small.add(cast(u32, index))
            }
            else
            {
                large.add(cast(u32, index))
            }
        }

        while small.count and large.count
        {
            let less = small.popBack()
            let more = large.backPtr()
            .entries[less].threshold = cast(f32, scaled[less])
            .entries[less].other     = deref more
            scaled[deref more]       -= 1 - scaled[less]
            if scaled[deref more] < 1
            {
                small.add(large.popBack())
            }
        }

        // What remains is one within rounding.
        for index in small
        {
            .entries[index].threshold = 1
        }

        for index in large
        {
            .entries[index].threshold = 1
        }
    }

    // Returns the index chosen by the uniform numbers `u` and `v` in [0, 1).
    mtd const sample(u, v: f32)->u32
    {
        Swag.assert(.entries.count != 0, "the table is empty")
        let index = Math.min(cast(u64, u * cast(f32, .entries.count)), .entries.count - 1)
        let entry = .entries[index]
        return v < entry.threshold ? cast(u32, index) : entry.other
    }

    // Returns the probability that `sample` chooses `index`, from the thresholds and aliases.
    mtd const sampledProbability(index: u32)->f64
    {
        var result = cast(f64, .entries[index].threshold)
        for entry in .entries where entry.other == index and entry.threshold < 1
        {
            result += 1 - entry.threshold
        }

        return result / cast(f64, .entries.count)
    }
}
