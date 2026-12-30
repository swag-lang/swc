#global #[Swag.StrictSafety]
/*
--- Day 7: Some Assembly Required ---
This year, Santa brought little Bobby Tables a set of wires and bitwise logic gates! Unfortunately, little Bobby is a little under the recommended age range, and he needs help assembling the circuit.

Each wire has an identifier (some lowercase letters) and can carry a 16-bit signal (a number from 0 to 65535). A signal is provided to each wire by a gate, another wire, or some specific value. Each wire can only get a signal from one source, but can provide its signal to multiple destinations. A gate provides no signal until all of its inputs have a signal.

The included instructions booklet describes how to connect the parts together: x AND y -> z means to connect wires x and y to an AND gate, and then connect its output to wire z.

For example:

123 -> x means that the signal 123 is provided to wire x.
x AND y -> z means that the bitwise AND of wire x and wire y is provided to wire z.
p LSHIFT 2 -> q means that the value from wire p is left-shifted by 2 and then provided to wire q.
NOT e -> f means that the bitwise complement of the value from wire e is provided to wire f.
Other possible gates include OR (bitwise OR) and RSHIFT (right-shift). If, for some reason, you'd like to emulate the circuit instead, almost all programming languages (for example, C, JavaScript, or Python) provide operators for these gates.

For example, here is a simple circuit:

123 -> x
456 -> y
x AND y -> d
x OR y -> e
x LSHIFT 2 -> f
y RSHIFT 2 -> g
NOT x -> h
NOT y -> i
After it is run, these are the signals on the wires:

d: 72
e: 507
f: 492
g: 114
h: 65412
i: 65079
x: 123
y: 456
In little Bobby's kit's instructions booklet (provided as your puzzle input), what signal is ultimately provided to wire a?
*/

using Core

// The gate that drives one wire of the circuit.
internal enum Day7Gate
{
    Copy
    Not
    And
    Or
    LShift
    RShift
}

// The source of one wire: a gate and its operands, each a wire name or a decimal signal.
internal struct Day7Wire
{
    gate:  Day7Gate
    left:  String
    right: String     // Empty for the one-operand gates.
}

// The circuit described by the booklet, with the signals computed so far.
internal struct Day7Circuit
{
    wires:   HashTable!{String, Day7Wire}
    signals: HashTable!{String, u16}
}

impl Day7Circuit
{
    // Reads the booklet and connects every wire to its source.
    mtd load()
        where ends .wires
    {
        let dataPath = Path.combine(Path.directoryName(#file), "7.txt")
        let lines    = expect File.readAllLines(dataPath)

        var copy   = expect Parser.RegExp.create(#raw "(\w+) -> (\w+)")
        var binary = expect Parser.RegExp.create(#raw "(\w+) (\w+) (\w+) -> (\w+)")
        var negate = expect Parser.RegExp.create(#raw "NOT (\w+) -> (\w+)")
        for line in lines
        {
            if copy.match(deref line)
            {
                .wires.add(copy[2], Day7Wire{gate: .Copy, left: String.from(copy[1])})
            }
            else if binary.match(deref line)
            {
                var gate: Day7Gate
                switch binary[2]
                {
                case "AND":    gate = .And
                case "OR":     gate = .Or
                case "LSHIFT": gate = .LShift
                default:       gate = .RShift
                }

                .wires.add(binary[4], Day7Wire{gate: gate, left: String.from(binary[1]), right: String.from(binary[3])})
            }
            else if negate.match(deref line)
            {
                .wires.add(negate[2], Day7Wire{gate: .Not, left: String.from(negate[1])})
            }
        }
    }

    // Returns the signal of `operand`, a wire name or a decimal value, computing each wire once.
    mtd signal(operand: string)->u16
        where ends .signals
    {
        if Latin1.isDigit(operand[0])
        {
            return expect StrConv.toU16(operand)
        }

        if .signals.contains(operand)
        {
            return .signals.find(operand).value
        }

        let wire = .wires.find(operand).value
        var value: u16
        switch wire.gate
        {
        case .Copy:   value = .signal(wire.left)
        case .Not:    value = ~.signal(wire.left)
        case .And:    value = .signal(wire.left) & .signal(wire.right)
        case .Or:     value = .signal(wire.left) | .signal(wire.right)
        case .LShift: value = .signal(wire.left) << .signal(wire.right)
        case .RShift: value = .signal(wire.left) >> .signal(wire.right)
        }

        .signals.add(operand, value)
        return value
    }
}

func day7A()
{
    var circuit: Day7Circuit
    circuit.load()
    let result = circuit.signal("a")
    Swag.assert(result == 46065)
}
