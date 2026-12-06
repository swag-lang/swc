#global private

// Real-life example: evaluate a small crossed-signal control board and flag
// outputs that clearly violate the expected ripple-carry wiring rules.

const MaxWires    = 96
const MaxGates    = 64
const MaxSuspects = 32

enum GateOp: u8
{
    And
    Or
    Xor
}

struct WireValue
{
    name:  string
    value: u8
}

struct LogicGate
{
    left:   string
    op:     GateOp
    right:  string
    output: string
}

struct BoardAudit
{
    outputValue:  u64
    suspectCount: u32
    suspects:     [MaxSuspects] string
}

func stringLess(left, right: string)->bool
{
    let leftBytes    = cast([..] const u8, left)
    let rightBytes   = cast([..] const u8, right)
    let commonLength = Swag.min(leftBytes.count, rightBytes.count)

    for idx in commonLength
    {
        let index = cast(u32, idx)
        if leftBytes[index] < rightBytes[index]
        {
            return true
        }
        if leftBytes[index] > rightBytes[index]
        {
            return false
        }
    }

    return leftBytes.count < rightBytes.count
}

func parseWireIndex(name: string)->u32
{
    let bytes = cast([..] const u8, name)
    Swag.assert(bytes.count == 3)
    Swag.assert(bytes[1] >= '0' and bytes[1] <= '9')
    Swag.assert(bytes[2] >= '0' and bytes[2] <= '9')
    return cast(u32, (bytes[1] - '0')) * 10_u32 + cast(u32, (bytes[2] - '0'))
}

func startsWith(name: string, prefix: u8)->bool
{
    let bytes = cast([..] const u8, name)
    return bytes.count == 3 and bytes[0] == prefix
}

func isInputWire(name: string)->bool
{
    return startsWith(name, 'x'_u8) or startsWith(name, 'y'_u8)
}

func isOutputWire(name: string)->bool
{
    return startsWith(name, 'z'_u8)
}

func isLeastSignificantInputPair(left, right: string)->bool
{
    return (left == "x00" and right == "y00") or (left == "y00" and right == "x00")
}

func evaluateGate(leftValue, rightValue: u8, op: GateOp)->u8
{
    if op == GateOp.And
    {
        return leftValue & rightValue
    }
    if op == GateOp.Or
    {
        return leftValue | rightValue
    }
    return leftValue ^ rightValue
}

func findWireIndex(wireNames: [..] const string, wireCount: u32, name: string)->u32
{
    for idx in wireCount
    {
        let index = cast(u32, idx)
        if wireNames[index] == name
        {
            return index
        }
    }

    return Swag.U32.Max
}

func registerSuspect(suspects: [..] string, suspectCount: *u32, name: string)
{
    for idx in deref suspectCount
    {
        let index = cast(u32, idx)
        if suspects[index] == name
        {
            return
        }
    }

    Swag.assert(deref suspectCount < MaxSuspects)
    suspects[deref suspectCount] = name
    deref suspectCount += 1
}

func hasConsumerOp(gates: [..] const LogicGate, wireName: string, op: GateOp)->bool
{
    for gate in gates
    {
        if gate.op == op and (gate.left == wireName or gate.right == wireName)
        {
            return true
        }
    }

    return false
}

func highestOutputBit(gates: [..] const LogicGate)->u32
{
    var result: u32

    for gate in gates
    {
        if isOutputWire(gate.output)
        {
            let index = parseWireIndex(gate.output)
            if index > result
            {
                result = index
            }
        }
    }

    return result
}

func sortSuspects(suspects: [..] string, suspectCount: u32)
{
    for index in suspectCount
    {
        let left = cast(u32, index)
        for idx in suspectCount
        {
            let right = cast(u32, idx)
            if right <= left
            {
                continue
            }

            if stringLess(suspects[right], suspects[left])
            {
                let temp = suspects[left]
                suspects[left]  = suspects[right]
                suspects[right] = temp
            }
        }
    }
}

func suspectsMatch(audit: BoardAudit, expected: [..] const string)->bool
{
    if audit.suspectCount != cast(u32, expected.count)
    {
        return false
    }

    for idx in audit.suspectCount
    {
        let index = cast(u32, idx)
        if audit.suspects[index] != expected[index]
        {
            return false
        }
    }

    return true
}

func auditBoard(initialWires: [..] const WireValue, gates: [..] const LogicGate)->BoardAudit
{
    var result:        BoardAudit        = BoardAudit{outputValue: 0, suspectCount: 0, suspects: ""}
    var wireNames:     [MaxWires] string = ""
    var wireKnown:     [MaxWires] bool
    var wireValues:    [MaxWires] u8
    var wireNameSlice: [..] string       = wireNames
    var suspectSlice:  [..] string       = result.suspects
    var wireCount:     u32

    for wire in initialWires
    {
        Swag.assert(wireCount < MaxWires)
        wireNames[wireCount]  = wire.name
        wireKnown[wireCount]  = true
        wireValues[wireCount] = wire.value
        wireCount += 1
    }

    Swag.assert(gates.count <= MaxGates)
    var gateResolved:  [MaxGates] bool
    var resolvedCount: u32

    while resolvedCount < cast(u32, gates.count)
    {
        var progress = false

        for gate, gateIndex in gates
        {
            if gateResolved[gateIndex]
            {
                continue
            }

            let leftIndex  = findWireIndex(wireNameSlice, wireCount, gate.left)
            let rightIndex = findWireIndex(wireNameSlice, wireCount, gate.right)
            if leftIndex == Swag.U32.Max or rightIndex == Swag.U32.Max
            {
                continue
            }
            if not wireKnown[leftIndex] or not wireKnown[rightIndex]
            {
                continue
            }

            var outputIndex = findWireIndex(wireNameSlice, wireCount, gate.output)
            if outputIndex == Swag.U32.Max
            {
                Swag.assert(wireCount < MaxWires)
                outputIndex = wireCount
                wireNames[wireCount] = gate.output
                wireCount   += 1
            }

            wireValues[outputIndex] = evaluateGate(wireValues[leftIndex], wireValues[rightIndex], gate.op)
            wireKnown[outputIndex]  = true
            gateResolved[gateIndex] = true
            resolvedCount           += 1
            progress                = true
        }

        Swag.assert(progress)
    }

    for index in wireCount
    {
        let wireIndex = cast(u32, index)
        if wireKnown[wireIndex] and isOutputWire(wireNames[wireIndex]) and wireValues[wireIndex] != 0
        {
            let bitIndex = parseWireIndex(wireNames[wireIndex])
            result.outputValue |= 1_u64 << bitIndex
        }
    }

    let highestZ = highestOutputBit(gates)
    for gate in gates
    {
        if isOutputWire(gate.output) and
           parseWireIndex(gate.output) != highestZ and
           gate.op != GateOp.Xor
        {
            registerSuspect(suspectSlice, ref result.suspectCount, gate.output)
        }

        if not isOutputWire(gate.output) and
           gate.op == GateOp.Xor and
           not isInputWire(gate.left) and
           not isInputWire(gate.right)
        {
            registerSuspect(suspectSlice, ref result.suspectCount, gate.output)
        }

        if gate.op == GateOp.And and
           not isLeastSignificantInputPair(gate.left, gate.right) and
           not hasConsumerOp(gates, gate.output, GateOp.Or)
        {
            registerSuspect(suspectSlice, ref result.suspectCount, gate.output)
        }

        if gate.op == GateOp.Xor and
           isInputWire(gate.left) and
           isInputWire(gate.right) and
           not isLeastSignificantInputPair(gate.left, gate.right) and
           not hasConsumerOp(gates, gate.output, GateOp.Xor)
        {
            registerSuspect(suspectSlice, ref result.suspectCount, gate.output)
        }
    }

    sortSuspects(suspectSlice, result.suspectCount)
    return result
}

#test
{
    const sampleInputs: [10] WireValue =
        [
        WireValue{name: "x00", value: 1},
        WireValue{name: "x01", value: 0},
        WireValue{name: "x02", value: 1},
        WireValue{name: "x03", value: 1},
        WireValue{name: "x04", value: 0},
        WireValue{name: "y00", value: 1},
        WireValue{name: "y01", value: 1},
        WireValue{name: "y02", value: 1},
        WireValue{name: "y03", value: 1},
        WireValue{name: "y04", value: 1}
        ]

    const sampleGates: [36] LogicGate =
        [
        LogicGate{left: "ntg", op: GateOp.Xor, right: "fgs", output: "mjb"},
        LogicGate{left: "y02", op: GateOp.Or, right: "x01", output: "tnw"},
        LogicGate{left: "kwq", op: GateOp.Or, right: "kpj", output: "z05"},
        LogicGate{left: "x00", op: GateOp.Or, right: "x03", output: "fst"},
        LogicGate{left: "tgd", op: GateOp.Xor, right: "rvg", output: "z01"},
        LogicGate{left: "vdt", op: GateOp.Or, right: "tnw", output: "bfw"},
        LogicGate{left: "bfw", op: GateOp.And, right: "frj", output: "z10"},
        LogicGate{left: "ffh", op: GateOp.Or, right: "nrd", output: "bqk"},
        LogicGate{left: "y00", op: GateOp.And, right: "y03", output: "djm"},
        LogicGate{left: "y03", op: GateOp.Or, right: "y00", output: "psh"},
        LogicGate{left: "bqk", op: GateOp.Or, right: "frj", output: "z08"},
        LogicGate{left: "tnw", op: GateOp.Or, right: "fst", output: "frj"},
        LogicGate{left: "gnj", op: GateOp.And, right: "tgd", output: "z11"},
        LogicGate{left: "bfw", op: GateOp.Xor, right: "mjb", output: "z00"},
        LogicGate{left: "x03", op: GateOp.Or, right: "x00", output: "vdt"},
        LogicGate{left: "gnj", op: GateOp.And, right: "wpb", output: "z02"},
        LogicGate{left: "x04", op: GateOp.And, right: "y00", output: "kjc"},
        LogicGate{left: "djm", op: GateOp.Or, right: "pbm", output: "qhw"},
        LogicGate{left: "nrd", op: GateOp.And, right: "vdt", output: "hwm"},
        LogicGate{left: "kjc", op: GateOp.And, right: "fst", output: "rvg"},
        LogicGate{left: "y04", op: GateOp.Or, right: "y02", output: "fgs"},
        LogicGate{left: "y01", op: GateOp.And, right: "x02", output: "pbm"},
        LogicGate{left: "ntg", op: GateOp.Or, right: "kjc", output: "kwq"},
        LogicGate{left: "psh", op: GateOp.Xor, right: "fgs", output: "tgd"},
        LogicGate{left: "qhw", op: GateOp.Xor, right: "tgd", output: "z09"},
        LogicGate{left: "pbm", op: GateOp.Or, right: "djm", output: "kpj"},
        LogicGate{left: "x03", op: GateOp.Xor, right: "y03", output: "ffh"},
        LogicGate{left: "x00", op: GateOp.Xor, right: "y04", output: "ntg"},
        LogicGate{left: "bfw", op: GateOp.Or, right: "bqk", output: "z06"},
        LogicGate{left: "nrd", op: GateOp.Xor, right: "fgs", output: "wpb"},
        LogicGate{left: "frj", op: GateOp.Xor, right: "qhw", output: "z04"},
        LogicGate{left: "bqk", op: GateOp.Or, right: "frj", output: "z07"},
        LogicGate{left: "y03", op: GateOp.Or, right: "x01", output: "nrd"},
        LogicGate{left: "hwm", op: GateOp.And, right: "bqk", output: "z03"},
        LogicGate{left: "tgd", op: GateOp.Xor, right: "rvg", output: "z12"},
        LogicGate{left: "tnw", op: GateOp.Or, right: "pbm", output: "gnj"}
        ]

    let sampleAudit = auditBoard(sampleInputs, sampleGates)

    Swag.require(sampleAudit.outputValue == 2024_u64)

    const swappedInputs: [6] WireValue =
        [
        WireValue{name: "x00", value: 1},
        WireValue{name: "x01", value: 0},
        WireValue{name: "x02", value: 1},
        WireValue{name: "y00", value: 1},
        WireValue{name: "y01", value: 1},
        WireValue{name: "y02", value: 0}
        ]

    const swappedAdder: [12] LogicGate =
        [
        LogicGate{left: "x00", op: GateOp.Xor, right: "y00", output: "z00"},
        LogicGate{left: "x00", op: GateOp.And, right: "y00", output: "c01"},
        LogicGate{left: "x01", op: GateOp.Xor, right: "y01", output: "s01"},
        LogicGate{left: "x01", op: GateOp.And, right: "y01", output: "z01"},
        LogicGate{left: "s01", op: GateOp.Xor, right: "c01", output: "a01"},
        LogicGate{left: "s01", op: GateOp.And, right: "c01", output: "t01"},
        LogicGate{left: "t01", op: GateOp.Or, right: "z01", output: "c02"},
        LogicGate{left: "x02", op: GateOp.Xor, right: "y02", output: "s02"},
        LogicGate{left: "x02", op: GateOp.And, right: "y02", output: "a02"},
        LogicGate{left: "s02", op: GateOp.Xor, right: "c02", output: "z02"},
        LogicGate{left: "s02", op: GateOp.And, right: "c02", output: "t02"},
        LogicGate{left: "t02", op: GateOp.Or, right: "a02", output: "z03"}
        ]

    let swappedAudit = auditBoard(swappedInputs, swappedAdder)
    const expectedSuspects: [2] string = ["a01", "z01"]

    Swag.require(swappedAudit.outputValue == 8_u64)
    Swag.require(suspectsMatch(swappedAudit, expectedSuspects))
}
