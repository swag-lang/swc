```swag
#[Swag.Inline]
func clamp!{T}(value, low, high: T)->T => value < low ? low : value > high ? high : value

struct Point
{
    x, y: s32
}

// Reads the shape of a struct at compile time.
#[Swag.ConstExpr]
func fieldCount!{T}()->u64 => #typeof(T).fields.count

#test
{
    const Powers: [4] s32 = #run
    {
        var table: [4] s32
        for i in table.count
        {
            table[i] = 1 << cast(u32, i)
        }
        return table
    }

    #assert(Powers[3] == 8)
    #assert(fieldCount!{Point}() == 2)
    Swag.assert(clamp(12, 0, 10) == 10)
}
