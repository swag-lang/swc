#global internal
#global namespace Semantic

using Core

// Writes all that decides the result of an evaluation as a list of words, which is the same in any other program where
// the evaluation gives the same result.
//
// It starts from the expression, and follows the functions that its code names, the data that it reads, and what this
// data leads to. A function, a value and a host function are named by the order that the walk meets them in, so that the
// words depend neither on an index nor on a place in the data.
struct EvaluationWalk
{
    program: *Program
    image:   *const Image

    words:     Array!{u64}
    functions: Array!{u32}      // Functions in order, by their index in the program. The first one is `NoValue`
    values:    Array!{u32}      // Values in order, by their place in the data map
    expanded:  Array!{bool}     // Tells the functions whose code is in the words

    private
    {
        functionOrders: HashTable!{u32, u32}
        valueOrders:    HashTable!{u32, u32}
        hostOrders:     HashTable!{u32, u32}
        hosts:          Array!{u32}
        marks:          [2] u64     // Bytes of the data that tell a program that the compiler runs it
        keepsWrites:    bool        // The variables that it changes can stay so
        module:         u32         // Module whose variables stay
    }
}

// Stands for the words of a walk.
alias EvaluationKey = [2] u64

// Tells which code a walk reads. The other functions only count as something with an address.
enum WalkDepth
{
    Whole       // Every function of the image
    Outline     // The expression and what it calls itself
    Ran         // The functions that a list gives, by their place in the image
    Chosen      // The functions that a list gives, by their order in the walk
}

impl EvaluationWalk
{
    // Walks through the image of an evaluation of `body`. `chosen` is the list of `.Ran` and of `.Chosen`.
    mtd run(body: *const Body, depth: WalkDepth, chosen: [..] const bool = [])
    {
        let own = ref .program.units[body.unit]
        .keepsWrites = body.keepsWrites and not own.isLazy
        .module      = own.module
        .marks       = [contextPlace(.program, "__isCompiler"), .program.module.interpreted - #wrap 1]
        .words.clear()
        .functions.clear()
        .values.clear()
        .expanded.clear()
        .hosts.clear()
        .functionOrders.clear()
        .valueOrders.clear()
        .hostOrders.clear()
        .functions.add(NoValue)
        .functionOrders.add(NoValue, 0)

        var function, value, host: u64
        var outline = 1_u64
        while function < .functions.count or value < .values.count or host < .hosts.count
        {
            if function < .functions.count
            {
                let place  = .image.places.tryFind(.functions[function])
                var isRead = function == 0 or place != null
                switch depth
                {
                case .Whole:   break
                case .Outline: isRead = isRead and function < outline
                case .Ran:     isRead = isRead and chosen[place != null ? place.value : 0]
                case .Chosen:  isRead = isRead and function < chosen.count and chosen[function]
                }

                .expanded.add(isRead)
                .words.add(isRead ? 1 : 0)
                if isRead
                {
                    .addFunction(.image.functionAt(.program, place != null ? place.value : 0), function == 0)
                }

                function += 1
                if function == 1
                {
                    outline = .functions.count
                }
            }
            else if value < .values.count
            {
                .addValue(.values[value])
                value += 1
            }
            else
            {
                let known = ref .program.module.hosts[.hosts[host]]
                .addText(known.name)
                .addText(known.library)
                host += 1
            }
        }
    }

    // Adds the layout of a type, which decides how a result is read.
    mtd addType(type: TypeId)
    {
        let types = ref .program.types
        var orders: HashTable!{u32, u32}
        var list:   Array!{TypeId}
        list.add(type)
        orders.add(cast(u32, type), 0)
        var index = 0_u64
        while index < list.count
        {
            let current = list[index]
            let record  = deref types.get(current)
            let kind    = types.storageKind(current)
            index += 1
            .words.add([cast(u64, record.kind), cast(u64, kind), cast(u64, record.flags), types.sizeOf(current), record.align, record.count])
            .words.add(isInfoPointer(.program, current) ? 1 : 0)
            if record.element != Native.Invalid
            {
                .words.add(orderOf(ref orders, ref list, record.element))
            }

            if kind != .Struct and kind != .Record
            {
                continue
            }

            let layout = deref types.structOf(current)
            .words.add(layout.fieldCount)
            for i in layout.fieldCount
            {
                let field = deref ref types.fields[layout.firstField + i]
                .words.add(field.offset)
                .words.add(orderOf(ref orders, ref list, field.type))
            }
        }
    }

    mtd addText(text: string)
    {
        .words.add(text.count)
        .addBytes(cast([..] const u8, text))
    }

    // Returns the number that stands for the words.
    mtd const key()->EvaluationKey
    {
        let bytes = Swag.makeSlice(cast([*] const u8, .words.storage()), .words.count * 8)
        return [Hash.xxHash64(bytes), Hash.xxHash64(bytes, seed: 0x9E37_79B9_7F4A_7C15)]
    }

    // Returns the order of a function given by its index in the program, or `NoValue`.
    mtd const findFunction(index: u32)->u32
    {
        let known = .functionOrders.tryFind(index)
        return known != null ? known.value : NoValue
    }

    // Returns the order of a value given by its place in the data map, or `NoValue`.
    mtd const findValue(index: u32)->u32
    {
        let known = .valueOrders.tryFind(index)
        return known != null ? known.value : NoValue
    }
}

private impl EvaluationWalk
{
    // Returns the order of an item, which it gets the first time.
    func orderOf(orders: *HashTable!{u32, u32}, list: *Array!{u32}, item: u32)->u64
    {
        if let known = orders.tryFind(item)
        {
            return known.value
        }

        orders.add(item, cast(u32, list.count))
        list.add(item)
        return list.count - 1
    }

    mtd functionOrder(index: u32)->u64 => orderOf(ref .functionOrders, ref .functions, index)

    // Adds bytes, with zeros after them up to a whole word. Returns the place of the first one.
    #[Swag.Discardable]
    mtd addBytes(bytes: [..] const u8)->u64
    {
        let first = .words.count
        .words.growResize(first + (bytes.count + 7) / 8)
        Memory.copy(.words.storage() + first, bytes.buffer, bytes.count)
        return first
    }

    // Adds an address in the data: its value, then its place there.
    mtd addPlace(offset: u64)
    {
        let index = .program.dataMap.indexOf(offset)
        .words.add(orderOf(ref .valueOrders, ref .values, index))
        .words.add(offset - .program.dataMap.starts[index])
    }

    mtd addFunction(function: *const IrFunction, isFirst: bool)
    {
        var flags = function.name == "Swag.multiplyWide" ? 1_u64 : 0
        for flag in [function.isKept, function.isInlined, function.isOpening, function.findsContext, function.hasNewResult, function.isWindows, function.isStrictFloat]
        {
            flags = flags * 2 + (flag ? 1 : 0)
        }

        .words.add([flags,
                    cast(u64, function.returnType) |
                    cast(u64, function.words[0]) << 8 |
                    cast(u64, function.words[1]) << 16,
                    function.paramCount,
                    function.values.count,
                    function.slots.count,
                    function.blocks.count,
                    function.arguments.count,
                    function.code.count])
        .addBytes(Swag.makeSlice(cast([*] const u8, function.values.storage()), function.values.count * #sizeof(IrType)))
        .addBytes(Swag.makeSlice(cast([*] const u8, function.arguments.storage()), function.arguments.count * #sizeof(IrValue)))
        for ref slot in function.slots
        {
            .words.add(slot.size | cast(u64, slot.align) << 32)
        }

        for ref block in function.blocks
        {
            .words.add(block.first | cast(u64, block.count) << 32)
        }

        .words.reserve(.words.count + function.code.count * 4)
        for ref inst in function.code
        {
            // The position only matters for a message, and an evaluation that has one is not kept.
            var first = cast(u64, inst.a)
            var imm   = inst.imm
            if inst.op == .Call or inst.op == .FuncAddress
            {
                first = .functionOrder(inst.a)
            }
            else if inst.op == .CallHost or inst.op == .HostAddress
            {
                first = orderOf(ref .hostOrders, ref .hosts, inst.a)
            }
            else if inst.op == .GlobalAddress
            {
                // The result has its place after the data.
                let isResult = isFirst and imm >= .image.place
                let index    = isResult ? 0_u32 : .program.dataMap.indexOf(imm)
                first = isResult ? 0_u64 : orderOf(ref .valueOrders, ref .values, index) + 1
                imm   = isResult ? imm - .image.place : imm - .program.dataMap.starts[index]
            }
            else if inst.op == .Const and imm == .program.context and imm != 0
            {
                // What prints receives an address of this process.
                first = 0
                imm   = 0
            }

            .words.add(cast(u64, inst.op) | cast(u64, inst.type) << 8 | cast(u64, inst.detail) << 32)
            .words.add(inst.dst | cast(u64, inst.b) << 32)
            .words.add(first)
            .words.add(imm)
        }
    }

    mtd addValue(index: u32)
    {
        let program  = .program
        let variable = deref ref program.module.variables[index]
        let start    = variable.offset
        let end      = start + variable.size
        .words.add([variable.size, variable.align, .staysChanged(start) ? 1_u64 : 0])
        for mark in .marks
        {
            .words.add(mark - #wrap start < variable.size ? mark - start : Swag.U64.Max)
        }

        // The bytes of an address say where its target is: they are left out.
        let first = .addBytes(program.module.data.toSlice()[start until end])
        let map   = ref program.dataMap
        var word  = map.nextWord(start, end)
        while word < end
        {
            for offset in Math.max(word, start) until Math.min(word + 8, end)
            {
                if let known = program.relocationAt(offset)
                {
                    .addAddress(deref known, start, first)
                    break
                }

                if offset % 4 == 0 and map.hasDistance(offset)
                {
                    let distance = cast #wrap (s32, program.readData(offset, 4))
                    .clearByte(first, offset - start, 4)
                    .words.add([Swag.U64.Max, offset - start])
                    .addPlace(cast #wrap (u64, cast(s64, offset + 4) + distance))
                }
            }

            word = map.nextWord(word + 8, end)
        }
    }

    // Adds an address of a value that starts at `start`, whose bytes start at the word `first`.
    mtd addAddress(item: IrRelocation, start, first: u64)
    {
        for i in 8_u32 where item.parts >> i & 1 != 0
        {
            .clearByte(first, item.offset - start + i, 1)
        }

        .words.add([item.offset - start, item.parts])
        if not item.isFunction
        {
            .words.add(0)
            .addPlace(item.target)
            return
        }

        // One that is being written has no address yet, and one that the image does not hold only stands for one.
        let index   = cast(u32, item.target)
        let known   = .image.places.tryFind(index)
        let isKnown = known != null and not .image.isStopped(known.value)
        let state   = .program.function(.program.owners[index]).bodyState
        .words.add(isKnown ? 1 : (known != null ? 2_u64 : 3) + (state == .Running ? 2 : state == .Failed ? 4 : 0))
        .words.add(.functionOrder(index))
    }

    // Clears bytes among those that start at the word `first`.
    mtd clearByte(first, place, count: u64)
    {
        Memory.clear(cast([*] u8, .words.storage() + first) + place, count)
    }

    // Tells whether an evaluation that changes the value at `start` changes the program, as [[keepWrites]] does.
    mtd const staysChanged(start: u64)->bool
    {
        let known = .keepsWrites ? .program.variables.tryFind(start) : null
        if known == null
        {
            return false
        }

        let symbol = ref .program.symbols[known.value]
        let unit   = ref .program.units[symbol.unit]
        return not unit.isOwn and not unit.isLazy and unit.module == .module and symbol.value.count == 0
    }
}
