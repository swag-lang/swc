#global #[Swag.StrictSafety]
#global private

struct Point
{
    x, y: s32
}

impl Point
{
    // Answers on 'x' only, so its answer and its storage deliberately disagree.
    mtd const opEquals(other: Point)->bool => x == other.x
}

// Two of these fit in one machine register, so the array is narrow enough to reach the scalar
// compare path unless a member with an answer of its own forces the aggregate one.
struct Tolerance
{
    value: s32
}

impl Tolerance
{
    // Two readings one unit apart count as the same reading.
    mtd const opEquals(other: Tolerance)->bool => value == other.value or value + 1 == other.value or value == other.value + 1
}

#[Swag.Optimize(false)]
func eqPoints(a, b: [2] Point)->bool => a == b
#[Swag.Optimize(false)]
func eqTolerances(a, b: [2] Tolerance)->bool => a == b
#[Swag.Optimize(false)]
func eqPlain(a, b: [4] s32)->bool => a == b

// A struct element answers through the 'opEquals' it owns.
#test
{
    Swag.require(Point{1, 2} == Point{1, 9})
    Swag.require(eqPoints([Point{1, 2}, Point{3, 4}], [Point{1, 9}, Point{3, 9}]))
    Swag.require(not eqPoints([Point{1, 2}, Point{3, 4}], [Point{1, 9}, Point{4, 9}]))
}

// An array no wider than a machine register still asks its elements.
#test
{
    Swag.require(eqTolerances([Tolerance{10}, Tolerance{20}], [Tolerance{11}, Tolerance{21}]))
    Swag.require(not eqTolerances([Tolerance{10}, Tolerance{20}], [Tolerance{11}, Tolerance{30}]))
}

// An element with nothing of its own to say still compares as one contiguous run.
#test
{
    Swag.require(eqPlain([1, 2, 3, 4], [1, 2, 3, 4]))
    Swag.require(not eqPlain([1, 2, 3, 4], [1, 2, 3, 5]))
}
