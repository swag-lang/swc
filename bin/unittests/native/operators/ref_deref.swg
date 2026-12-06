#global private

// 'ref' takes an address and 'deref' reads or writes through one. Both are prefix operators at the
// level of 'not' and '-', and both are keywords only where an operand follows them.

struct RefDerefPoint
{
    x, y: s32
}

struct RefDerefBox
{
    point: RefDerefPoint
    inner: *RefDerefPoint
}

func refDerefBump(value: *s32, by: s32)
{
    deref value += by
}

func refDerefSum(first, second: *s32)->s32 => deref first + deref second

#test
{
    // Address of a variable, a field and an element.
    var number = 5_s32
    var point  = RefDerefPoint{1, 2}
    var array  = [10_s32, 20, 30]

    let numberPtr = ref number
    let fieldPtr  = ref point.y
    let elemPtr   = ref array[1]
    Swag.require(deref numberPtr == 5)
    Swag.require(deref fieldPtr == 2)
    Swag.require(deref elemPtr == 20)

    // Write and compound assignment through a pointer.
    deref numberPtr = 7
    Swag.require(number == 7)
    deref numberPtr += 3
    Swag.require(number == 10)
    deref fieldPtr *= 4
    Swag.require(point.y == 8)
    deref elemPtr -= 5
    Swag.require(array[1] == 15)

    // 'ref' in call arguments.
    refDerefBump(ref number, 5)
    Swag.require(number == 15)
    Swag.require(refDerefSum(ref number, ref array[2]) == 45)

    // The whole pointed value.
    let pointPtr = ref point
    deref pointPtr = RefDerefPoint{40, 50}
    Swag.require(point.x == 40 and point.y == 50)
    let copy = deref pointPtr
    Swag.require(copy.y == 50)
}

#test
{
    // 'deref a.b' is 'deref (a.b)': the dereference covers the whole member chain.
    var target = RefDerefPoint{3, 4}
    var box    = RefDerefBox{inner: ref target}
    Swag.require((deref box.inner).y == 4)
    Swag.require(deref box.inner == RefDerefPoint{3, 4})
    (deref box.inner).x = 30
    Swag.require(target.x == 30)

    var number = 9_s32
    var holder = ref number
    var pp     = ref holder
    Swag.require(deref deref pp == 9)
    deref deref pp = 11
    Swag.require(number == 11)

    // Prefix operators bind tighter than binary ones.
    Swag.require(deref holder + 1 == 12)
    Swag.require(-deref holder == -11)
}

#test
{
    // 'for ref' binds the mutable address of each element.
    var values = [1_s32, 2, 3]
    for ref value in values
    {
        deref value *= 10
    }

    Swag.require(values[0] == 10 and values[1] == 20 and values[2] == 30)

    var points = [RefDerefPoint{1, 2}, RefDerefPoint{3, 4}]
    for ref point, index in points
    {
        point.x += cast(s32, index)
        deref point = RefDerefPoint{point.x + 100, point.y}
    }

    Swag.require(points[0].x == 101 and points[1].x == 104)
}

#test
{
    // A closure writes the outer variable through 'ref'.
    var counter = 0
    let add     = func|ref counter|(amount: s32) { counter += amount }
    add(2)
    add(3)
    Swag.require(counter == 5)

    var other = 1
    let addTotal = func|total = ref other|(amount: s32) { deref total += amount }
    addTotal(4)
    Swag.require(other == 5)
}

func refDerefNameCall(ref: s32)->s32 => ref + 1

#test
{
    // Elsewhere the words stay names: a declaration, an index, a member, an operand of 'and'.
    let ref   = 3
    let deref = [4, 5, 6]
    Swag.require(ref == 3)
    Swag.require(deref[1] == 5)
    Swag.require(ref > 0 and true)
    Swag.require(refDerefNameCall(ref: ref) == 4)

    struct Named
    {
        ref:   s32
        deref: s32
    }

    let named = Named{7, 8}
    Swag.require(named.ref == 7 and named.deref == 8)

    // The keyword form applies when an operand follows.
    let word = 12
    let ptr  = ref word
    Swag.require(deref ptr == 12)
}
