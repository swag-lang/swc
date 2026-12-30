#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Writes the bodies of related functions the same way: all `=> e`, or all `{ return e }`.
//
// Returns whether something changed. The text must then be parsed again, since tokens come and go.
func uniformBodies(model: *Model)->bool
    where ends model.text
{
    var groups: BodyGroups
    var shapes: Array!{BodyShape}
    var changed = false
    groups.findClosures(model, model.options.uniformClosureBodies)
    for i in groups.count
    {
        let group = groups.at(i)
        let shape = collectShapes(model, group, ref shapes)
        if not shape.isMixed()
        {
            continue
        }

        for index, item in group
        {
            let body = model.functionBodies[index]
            if shape.compact
            {
                changed = (shapes[item].valid and removeBraces(model, body, shapes[item])) or changed
            }
            else if not shapes[item].braced and shapes[item].valid and shapes[item].braceable
            {
                addBraces(model, body, shapes[item])
                changed = true
            }
        }
    }

    groups.findFunctions(model, model.options.uniformFunctionBodies)
    for i in groups.count
    {
        let group = groups.at(i)
        let shape = collectShapes(model, group, ref shapes)
        if not shape.isMixed() or not shape.compact or not areValid(shapes.toSlice())
        {
            continue
        }

        for index, item in group
        {
            changed = removeBraces(model, model.functionBodies[index], shapes[item]) or changed
        }
    }

    return changed
}

private func collectShapes(model: *const Model, group: [..] const u32, shapes: *Array!{BodyShape})->GroupShape
{
    var result: GroupShape
    shapes.clear()
    for index in group
    {
        shapes.add(shapeOf(model, ref model.functionBodies[index]))
        result.add(shapes.back())
    }

    return result
}

private func areValid(shapes: [..] const BodyShape)->bool
{
    for ref shape in shapes where not shape.valid
    {
        return false
    }

    return true
}

// Makes `=> e` from `{ return e }` and returns whether it could.
private func removeBraces(model: *Model, body: FunctionBody, shape: BodyShape)->bool
{
    let previous = shape.unbraceable ? model.previous(body.open) : NoPiece
    if previous == NoPiece or model.pieces[previous].comment != .None
    {
        return false
    }

    model.replaceText(body.open, "=>")
    model.setSpaces(body.open, 1)
    model.pieces[shape.first].removed = true
    model.pieces[body.last].removed   = true
    return true
}

// Makes `{ return e }` from `=> e`.
private func addBraces(model: *Model, body: FunctionBody, shape: BodyShape)
{
    let open = model.textEnd()
    discard model.addText("{")
    discard model.addText(model.lineEnding())
    discard model.addText("return")
    model.pieces[body.arrow].text = model.textSince(open)

    // The piece can be a number, whose text would be rewritten.
    let last  = ref model.pieces[shape.last]
    let close = model.textEnd()
    model.appendSpan(last.text)
    discard model.addText(model.lineEnding())
    discard model.addText("}")
    last.text = model.textSince(close)
    last.kind = .Identifier
}
