#global internal
#global namespace Viewers.Model.Unreal

using Core

// Writes the program of a material from the statements of its graph.
//
// A material of several layers reads every texture of every layer at each pixel, and most layers cover a part of the surface alone. The
// weight of a layer is known before its textures are read: where it is zero, the blend returns its base whatever the layer holds, and the
// program reads none of them.

impl MaterialColorGraph
{
    // Returns the statements that `outputs` need, each after what it reads.
    mtd write(outputs: [..] const u32)->String
    {
        var guards = .layerWeights(outputs)
        .orderGuards(ref guards)

        // The blends whose layer can hold no texel.
        var skipped: Array!{bool}
        skipped.resize(.statements.count + 1)
        for ref weights in guards
        {
            for weight in weights
            {
                skipped[weight] = true
            }
        }

        var written: Array!{bool}
        written.resize(.statements.count + 1)
        var result:  String
        var pending: Array!{u32}
        for output in outputs
        {
            pending.add(output)
            while not pending.isEmpty()
            {
                let id = pending.back()
                if written[id]
                {
                    pending.removeBack()
                    continue
                }

                let count     = pending.count
                let statement = ref .statements[id - 1]
                for input in statement.inputs where not written[input]
                {
                    pending.add(input)
                }

                for weight in guards[id] where not written[weight]
                {
                    pending.add(weight)
                }

                if pending.count == count
                {
                    pending.removeBack()
                    written[id] = true
                    .writeStatement(id, guards[id].toSlice(), statement.weight != 0 and skipped[statement.weight], ref result)
                }
            }
        }

        return #move result
    }

    // Returns, for each texture read, the weights that are all non-zero wherever one of `outputs` depends on it.
    private mtd layerWeights(outputs: [..] const u32)->Array!{Array!{u32}}
    {
        var result: #returntype
        var reached: Array!{bool}
        result.resize(.statements.count + 1)
        reached.resize(.statements.count + 1)
        for output in outputs
        {
            reached[output] = true
        }

        // An output is needed everywhere, even when another one blends it.
        // Statements read earlier ones only, so that every user of a value is visited before it.
        for index in reversed(.statements.count)
        {
            let id = cast(u32, index + 1)
            if not reached[id]
            {
                continue
            }

            let statement = ref .statements[index]
            for input in statement.inputs
            {
                var weights = result[id]
                if input == statement.layer and not weights.contains(statement.weight)
                {
                    weights.add(statement.weight)
                }

                if Slice.contains(outputs, input)
                {
                    continue
                }

                if not reached[input]
                {
                    reached[input] = true
                    result[input]  = #move weights
                    continue
                }

                let known = ref result[input]
                for i in reversed(known.count) where not weights.contains(known[i])
                {
                    known.removeAt(i)
                }
            }
        }

        for ref statement, index in .statements where not statement.isTexture
        {
            result[index + 1].clear()
        }

        return #move result
    }

    // Removes the weights that depend on the texture that they would guard, directly or through the guard of another one.
    private mtd orderGuards(guards: *Array!{Array!{u32}})
    {
        var wanted = #move deref guards
        guards.resize(wanted.count)
        for ref weights, texture in wanted
        {
            for weight in weights where not .depends(weight, cast(u32, texture), guards)
            {
                guards[texture].add(weight)
            }
        }
    }

    // Returns true if `from` is computed from `on`, given what guards the textures so far.
    private mtd depends(from, on: u32, guards: *const Array!{Array!{u32}})->bool
    {
        var seen: Array!{bool}
        seen.resize(.statements.count + 1)
        var pending: Array!{u32} = [from]
        while not pending.isEmpty()
        {
            let id = pending.popBack()
            if id == on
            {
                return true
            }

            if seen[id]
            {
                continue
            }

            seen[id] = true
            pending.add(.statements[id - 1].inputs.toSlice())
            pending.add(guards[id].toSlice())
        }

        return false
    }

    private mtd writeStatement(id: u32, weights: [..] const u32, isSkipped: bool, code: *String)
    {
        let statement = ref .statements[id - 1]
        let type      = statement.format == .Unsigned ? "U32x4" : "F32x4"
        if weights.count
        {
            deref code += Format.toString("    var v%: % = splat4(0)\n    if ", id, type)
            for weight, i in weights
            {
                deref code += Format.toString("%Swag.vecAny(v% != 0)", i ? " and " : "", weight)
            }

            deref code += Format.toString("\n    {\n        v% = %\n    }\n", id, statement.expression)
            return
        }

        if isSkipped
        {
            // What a layer computes from texels that it did not read can be anything, even not a number.
            deref code += Format.toString("    let v%: % = Swag.vecSelect(v% == 0, v%, %)\n", id, type, statement.weight, statement.base, statement.expression)
            return
        }

        deref code += Format.toString("    let v%: % = %\n", id, type, statement.expression)
        if not statement.x.isEmpty()
        {
            // Only a texture read at these coordinates uses the other pixels.
            deref code += Format.toString("    let x%: % = %\n    let y%: % = %\n    discard x%\n    discard y%\n",
                                    id, type, statement.x, id, type, statement.y, id, id)
        }
    }
}
