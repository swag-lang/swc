#global private

#[Swag.NoInline]
func runtimeValue(value: s32)->s32 => value

func makePair()->(s32, s32) => (runtimeValue(10), runtimeValue(20))

#test
{
    let (first, second) = makePair()
    Swag.require(first == 10 and second == 20)
    let (only,) = (runtimeValue(42),)
    Swag.require(only == 42)
    let (_, last) = makePair()
    Swag.require(last == 20)
}

#test
{
    let point  = {x: 10, y: 20}
    let {y, x} = point
    Swag.require(y == 20 and x == 10)
    let {y: vertical, x: _} = point
    Swag.require(vertical == 20)
}

#test
{
    var point = {x: runtimeValue(10), y: runtimeValue(20)}
    point = {y: runtimeValue(40), x: runtimeValue(30)}
    Swag.require(point.x == 30 and point.y == 40)
    let expected = {y: runtimeValue(40), x: runtimeValue(30)}
    Swag.require(point == expected)
    destructure {y: point.x, x: point.y} = point
    Swag.require(point.x == 40 and point.y == 30)
}

#test
{
    var pair: (s32, s32) = makePair()
    destructure (pair.item1, pair.item0) = pair
    Swag.require(pair.item0 == 20 and pair.item1 == 10)
}

func namedArgument(point: struct {x: s32, y: s32})->s32 => point.x * 100 + point.y

#test
{
    let x     = runtimeValue(10)
    let y     = runtimeValue(20)
    let point = {y, x}
    Swag.require(namedArgument(point) == 1020)
}

func makeReorderedRecord()->struct {y: s32, x: s32} => {y: runtimeValue(60), x: runtimeValue(50)}

#test
{
    var point = {x: runtimeValue(10), y: runtimeValue(20)}
    point = makeReorderedRecord()
    Swag.require(point.x == 50 and point.y == 60)
    var destination: struct {x: s32, y: s32} = makeReorderedRecord()
    Swag.require(destination.x == 50 and destination.y == 60)
}

#test
{
    const original:  struct {x: s32, y: s32} = {x: 10, y: 20}
    const reordered: struct {y: s32, x: s32} = original
    Swag.require(reordered.x == 10 and reordered.y == 20)
}

#test
{
    let nested = (runtimeValue(1), {x: runtimeValue(10), y: runtimeValue(20)})
    let (first, {y, x}) = nested
    Swag.require(first == 1 and y == 20 and x == 10)
    var a, b, c: s32
    destructure (a, {y: c, x: b}) = nested
    Swag.require(a == 1 and b == 10 and c == 20)
}

#test
{
    let {point: (first, second)} = {point: (10, 20)}
    Swag.require(first == 10 and second == 20)
}

#[Swag.NoInline]
func runtimeFloat(value: f64)->f64 => value

#test
{
    let positive = {value: runtimeFloat(0.0)}
    let negative = {value: runtimeFloat(-0.0)}
    Swag.require(positive == negative)
    let a = (runtimeFloat(0.0),)
    let b = (runtimeFloat(-0.0),)
    Swag.require(a == b)
}

#test
{
    const (first, {y}) = (1, {y: 2})
    #assert(first == 1 and y == 2)
}

#[Swag.NoInline]
func loadFloat(value: *const f64)->f64 => deref value

#test
{
    var zeros: [2] f64 = [0.0, -0.0]
    let positive       = {value: loadFloat(ref zeros[0])}
    let negative       = {value: loadFloat(ref zeros[1])}
    Swag.require(positive == negative)
}

#[Swag.NoInline]
func evaluateRecord(calls: *s32)->struct {y: s32, x: s32}
{
    deref calls += 1
    return {y: 20, x: 10}
}

#test
{
    var calls: s32
    var point = {x: 0, y: 0}
    point = evaluateRecord(ref calls)
    Swag.require(calls == 1 and point.x == 10 and point.y == 20)
    let {x, y} = evaluateRecord(ref calls)
    Swag.require(calls == 2 and x == 10 and y == 20)
}

#[Swag.NoInline]
func floatRecord(value: *const f64)->struct {value: f64} => {value: deref value}

#test
{
    var zeros: [2] f64 = [0.0, -0.0]
    Swag.require(floatRecord(ref zeros[0]) == floatRecord(ref zeros[1]))
    const left  = {point: {x: 10, y: 20}, tag: 3}
    const right = {tag: 3, point: {y: 20, x: 10}}
    #assert(left == right)
}

struct RecordCounter { value: s32 }

#[Swag.NoInline]
func countRecords(counter: maybe *RecordCounter)->s32
{
    if not counter
    {
        return 0
    }
    for
    {
        let {amount} = {amount: 1}
        counter.value += amount
        if counter.value == 3
        {
            break
        }
    }
    return counter.value
}

#test
{
    var counter: RecordCounter
    Swag.require(countRecords(ref counter) == 3)
}

#test
{
    var point: struct {x: s32, y: s32}
    destructure (point,) = ({y: 20, x: 10},)
    Swag.require(point.x == 10 and point.y == 20)
}

#test
{
    var calls: s32
    var point: struct {x: s32, y: s32}
    destructure (point,) = (evaluateRecord(ref calls),)
    Swag.require(calls == 1 and point.x == 10 and point.y == 20)
}

#test
{
    #[Swag.Macro]
    func applyBlock(body: #code)
    {
        #inject(body)
    }

    var first, second: s32
    (first) = 7
    applyBlock()
    {
        second = 9
    }

    destructure (first, {value: second}) = (second, {value: first})
    Swag.require(first == 9 and second == 7)
}
