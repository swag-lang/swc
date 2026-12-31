#global #[Swag.StrictSafety]
#global internal

// The first call visits n - 1. Its return means all smaller arguments down to the
// base case have succeeded. Each later call only repeats one of those results.
// Keep them in a sliding window and run the original arithmetic, including its
// overflow branch, in the order in which the first calls would return.
impl CallEvaluator
{
    mtd rollRecursion(function: *IrFunction, bits: u64, calls: s32)
        where ends function.blocks
        where ends function.code
        where ends function.values
    {
        let start = function.blocks[0]
        if start.count != 3 or .definition[0] != NoValue
        {
            return
        }

        let limit  = function.code[start.first]
        let test   = function.code[start.first + 1]
        let branch = function.code[start.first + 2]
        if limit.op != .Const or
           limit.imm == 0 or
           limit.imm > 8 or
           not isIntegerLess(test.op) or
           test.a != 0 or
           test.b != limit.dst or
           branch.op != .Branch or
           branch.dst != test.dst or
           function.terminatorOf(branch.a).op != .Return or
           branch.a == branch.b
        {
            return
        }

        let body   = branch.b
        let range  = function.blocks[body]
        let last   = function.code[range.first + range.count - 1]
        var result = last
        if last.op == .Branch and
           function.blocks[last.a].count == 1 and
           isStop(function, last.a) and
           function.blocks[last.b].count == 1
        {
            result = function.code[function.blocks[last.b].first]
        }

        if result.op != .Return or result.a == 0
        {
            return
        }

        var width = 0_u32
        var seen  = 0
        let end   = range.first + range.count - 1
        for at in range.first until end
        {
            let inst = function.code[at]
            if not writesValue(ref inst) or .definition[inst.dst] != at
            {
                return
            }

            switch inst.op
            {
            case .Call:
                let step = .distance(function, function.arguments[inst.b])
                if step == 0 or (seen == 0 and step != 1) or step > limit.imm
                {
                    return
                }

                width = Swag.max(width, step)
                seen  += 1

            case .Const, .Add, .Sub, .Mul, .Xor, .Or, .And, .LtS, .LtU:
                break

            default:
                return
            }
        }

        if seen != calls
        {
            return
        }

        .writeWindow(function, bits, width, body, result)
    }

    private mtd writeWindow(function: *IrFunction, bits: u64, width, body: u32, result: IrInst)
    {
        let range = function.blocks[body]
        let end   = range.first + range.count - 1

        // The small argument path handles 0..7 and the original leaf keeps negative
        // inputs. The first turn therefore computes result 8, using only known bytes.
        let type = function.returnType
        let init = function.addBlock()
        let next = function.addBlock()
        let done = function.addBlock()
        function.terminatorOf(0).b = init
        function.beginBlock(init)
        var history: [8] u32
        for i in width
        {
            history[i] = function.addValue(type)
            let value = (bits >> (8 * (7 - i))) & 255
            function.emit(init, {op: .Const, type: type, dst: history[i], a: NoValue, b: NoValue, imm: value})
        }

        let counter = function.addValue(type)
        let one     = function.addValue(type)
        function.emit(init, {op: .Const, type: type, dst: counter, a: NoValue, b: NoValue, imm: 8})
        function.emit(init, {op: .Const, type: type, dst: one, a: NoValue, b: NoValue, imm: 1})
        function.emit(init, {op: .Jump, dst: NoValue, a: body})
        for at in range.first until end
        {
            let inst = ref function.code[at]
            if inst.op == .Call
            {
                let step = .distance(function, function.arguments[inst.b])
                deref inst = IrInst{op: .Copy, type: type, dst: inst.dst, a: history[step - 1], b: NoValue, position: inst.position}
            }
        }

        // Resolve all call arguments before replacing their parameter reads.
        for at in range.first until end
        {
            let inst = ref function.code[at]
            if inst.op != .Const and inst.op != .Copy
            {
                if inst.a == 0
                {
                    inst.a = counter
                }

                if inst.b == 0
                {
                    inst.b = counter
                }
            }
        }

        if function.code[end].op == .Branch
        {
            function.terminatorOf(body).b = next
        }
        else
        {
            function.code[end] = {op: .Jump, dst: NoValue, a: next}
        }

        function.beginBlock(next)
        for i in width - 1
        {
            let target = width - i - 1
            function.emit(next, {op: .Copy, type: type, dst: history[target], a: history[target - 1], b: NoValue})
        }

        function.emit(next, {op: .Copy, type: type, dst: history[0], a: result.a, b: NoValue})
        let more = function.addValue(.I8)
        function.emit(next, {op: .LtU, type: type, dst: more, a: counter, b: 0})
        function.emit(next, {op: .Add, type: type, dst: counter, a: counter, b: one})
        function.emit(next, {op: .Branch, dst: more, a: body, b: done})
        function.beginBlock(done)
        function.emit(done, result)
    }
}
