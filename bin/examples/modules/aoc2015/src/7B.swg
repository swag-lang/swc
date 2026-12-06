/*
--- Part Two ---
Now, take the signal you got on wire a, override wire b to that signal, and reset the other wires (including wire a). What new signal is ultimately provided to wire a?
*/

using Core

#ast
{
    let dataPath = Path.combine(Path.directoryName(#file), "7.txt")

    var result: String

    var map: HashTable!{string, string}
    map = [{k: "AND", v: "&"}, {k: "OR", v: "|"}, {k: "LSHIFT", v: "<<"}, {k: "RSHIFT", v: ">>"}]

    expect
    {
        var lines = try File.readAllLines(dataPath)
        var r: Parser.RegExp
        for ref l in lines
        {
            l.makeUpper()
            result += "internal const "
            if try r.match(#raw "(\w+) -> B", deref l)
            {
                result += "B = 46065"
            }
            else if try r.match(#raw "(\w+) -> (\w+)", deref l)
            {
                result += r[2]
                result += " = "
                result += r[1]
            }
            else if try r.match(#raw "(\w+) (\w+) (\w+) -> (\w+)", deref l)
            {
                result += r[4]
                result += " = "
                result += r[1]
                result += " "
                result += map.find(r[2]).value
                result += " "
                result += r[3]
            }
            else if try r.match(#raw "NOT (\w+) -> (\w+)", deref l)
            {
                result += r[2]
                result += " = ~"
                result += r[1]
            }

            result += "\n"
        }
    }

    return cast(string, result)
}

func day7B()
{
    Swag.assert(A == 14134)
}
