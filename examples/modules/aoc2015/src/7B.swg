#global #[Swag.StrictSafety]
/*
--- Part Two ---
Now, take the signal you got on wire a, override wire b to that signal, and reset the other wires (including wire a). What new signal is ultimately provided to wire a?
*/

using Core

func day7B()
{
    var circuit: Day7Circuit
    circuit.load()

    // Wire 'b' now carries the first answer, and every other wire is computed again.
    let first = circuit.signal("a")
    circuit.signals.clear()
    circuit.signals.add("b", first)
    let result = circuit.signal("a")
    Swag.assert(result == 14134)
}
