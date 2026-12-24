#global private

struct Pool
{
    items: maybe [..] s32
    first: maybe *s32
}

impl Pool
{
    mtd clear()
        where ends .items
        where ends any Pool.first
    {
        .items = null
    }

    mtd keep(value: *s32) where .first keeps value
    {
        .first = value
    }
}

interface Named
{
    mtd const name()->string where result from me
}

impl Named for Pool
{
    mtd const impl name()->string where result from me => "pool"
}

func longest(a, b: string)->string where result from a or b => a.count > b.count ? a : b

// A clause does not choose between two functions: only a condition does.
func pick!{T}(value: T)->s32 where T == s32 where never allocates  => cast(s32, value)
func pick!{T}(value: T)->s32 where T == bool where never allocates => value ? 1 : 0

// The words are ordinary names everywhere else.
func words(result, ends, keeps, never: s32)->s32 => result + ends + keeps + never

var Kept: s32

#test
{
    var pool: Pool
    pool.keep(ref Kept)
    pool.clear()
    Swag.require(pool.items == null and pool.first != null)
    Swag.require(longest("a", "bc") == "bc")
    Swag.require(pick(3_s32) == 3 and pick(true) == 1)
    Swag.require(words(1, 2, 3, 4) == 10)
    let named: Named = pool
    Swag.require(named.name() == "pool")
}
