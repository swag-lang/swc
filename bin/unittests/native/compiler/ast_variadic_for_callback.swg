#global private

struct RegressionAstString
{
    buffer: [*] u8
    length: u64
}

impl RegressionAstString
{
    #[Implicit]
    mtd const opCast()->string
    {
        return Swag.makeString(.buffer, .length)
    }
}

struct RegressionAstBuilder
{
    buffer: [64] u8
    length: u64
}

impl RegressionAstBuilder
{
    mtd append(value: string)
    {
        Swag.memcpy(ref .buffer[.length], value.buffer, cast(u64, value.count))
        .length += cast(u64, value.count)
    }

    mtd const toString()->RegressionAstString
    {
        return RegressionAstString{cast([*] u8, ref .buffer[0]), .length}
    }
}

struct RegressionArray!{T}
{
    values: [2] T
    count:  u64
}

impl RegressionArray
{
    mtd add(value: T)
    {
        .values[.count] = value
        .count += 1
    }

    #[Macro]
    func opVisit!{ptr: bool}(const me, stmt: #code(item, index: u64))
    {

        if not .count
        {
            return
        }

        var scan = cast([*] T, ref .values[0]) - 1
        for idx in .count
        {
            scan += 1

            #static if ptr
            {
                #inject(stmt, item = scan, index = idx)
            }
            else
            {
                #inject(stmt, item = scan[0], index = idx)
            }
        }
    }
}

struct RegressionSignal!{T}
{
    arr: RegressionArray!{T}
}

impl RegressionSignal
{
    mtd opAssign!{op: Swag.Operator}(fn: T)
    {
        #assert(op == .AddAssign)
        .arr.add(fn)
    }

    mtd call(params: ...)
    {
        for fn in .arr
        {
            #ast
            {
                var sb: RegressionAstBuilder
                let ts = #typeof(T)
                sb.append("fn(assume cast(")
                sb.append(unwrap ts.parameters[0].pointedType.fullname)
                sb.append(", params[0]))\n")
                return sb.toString()
            }
        }
    }
}

var callbackTotal: s32

func addOne(value: *s32)
{
    discard value
    callbackTotal += 1
}

#test
{
    var signal: RegressionSignal!{func||(*s32)} = {arr: {values: [ref addOne, ref addOne], count: 0}}
    signal += ref addOne
    signal += func(value: *s32) { discard value; callbackTotal += 10 }

    var value = 123
    callbackTotal = 0
    signal.call(ref value)

    Swag.require(callbackTotal == 11)
}
