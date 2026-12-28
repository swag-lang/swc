#global internal
#global namespace Semantic

using Core

// A range capture. Its operand has already been evaluated by the closure.
private struct RangeCapture
{
    value: Operand
    node:  NodeId
    name:  NameId
}

private func matchRangeCaptures(body: *Body, lambda: NodeId, captured: [..] const Operand, target, source, second, scalar: *RangeCapture, element = Native.U32)->bool
{
    let tree     = body.tree()
    let captures = tree.childList(lambda, Slot.ClosureExpr.Captures)
    if captures.count != captured.count or captures.count > 3
    {
        return false
    }

    for capture, i in captures
    {
        let value      = captured[i]
        let node       = tree.child(capture, Slot.ClosureArgument.Value)
        let aliasToken = tree.child(capture, Slot.ClosureArgument.Alias)

        // A value capture was already detached by readCapture. In particular, do not
        // lower an initializer such as mask = nextMask() a second time on the host.
        if tree.node(capture).flags == 0 and
           value.type == element and
           scalar.name == 0 and
           (tree.kindOf(node) == .Identifier or aliasToken != NoToken)
        {
            let token = aliasToken != NoToken ? aliasToken : tree.node(node).token
            deref scalar = {value, node, body.program.nameOf(body.unit, token)}
            continue
        }

        // A borrowed vector gives the CPU and GPU the same capture syntax.
        // Snapshot the borrowed vector now, after all capture initializers.
        if tree.node(capture).flags == NodeFlag.CaptureConst and
           scalar.name == 0 and
           value.type == element and
           isVector(body.program, element) and
           value.kind == .Place and
           tree.kindOf(node) == .Identifier
        {
            let token = aliasToken != NoToken ? aliasToken : tree.node(node).token
            let copy  = body.addStorage(element)
            body.store(copy, value)
            deref scalar = {copy, node, body.program.nameOf(body.unit, token)}
            continue
        }

        if tree.kindOf(node) != .Identifier or
           value.kind != .Place or
           body.typeOf(value.type).kind != .Array or
           body.typeOf(value.type).element != element
        {
            return false
        }

        let name = body.program.nameOf(body.unit, aliasToken != NoToken ? aliasToken : tree.node(node).token)
        switch tree.node(capture).flags
        {
        case NodeFlag.CaptureAddress where target.name == 0 and aliasToken == NoToken: deref target = {value, node, name}
        case NodeFlag.CaptureConst where source.name == 0: deref source = {value, node, name}
        case NodeFlag.CaptureConst where second.name == 0: deref second = {value, node, name}
        default: return false
        }
    }

    return target.name != 0 and (scalar.name == 0 or source.name != 0)
}

// Probe the typed native closure first. Only total, independent maps may
// generate a second implementation. A failed match emits no shader or diagnostic.
private enum AutoOperand: u8
{
    Invalid
    Literal
    Scalar
    Element
}

private struct AutoMap
{
    index, source, second, scalar: NameId
    grid:                          bool
    partition:                     u32
    locals:                        HashTable!{NameId, bool}
    sourceRead, secondRead:        bool
    floating, volume:              bool
}

// Accept only the runtime neighbor methods resolved in this closure and
// offsets the device can lower. Their indices stay inside a nonempty grid.
// The runtime checks all array lengths and output disjointness before dispatch.
private func autoIndex(body: *Body, node: NodeId, map: *AutoMap)->bool
{
    if flatIndex(body, node, map.index, map.grid)
    {
        return true
    }

    let tree = body.tree()
    if not map.grid or map.volume or tree.kindOf(node) != .CallExpr
    {
        return false
    }

    let callee = tree.child(node, Slot.CallExpr.Callee)
    let method = body.program.gridReads.tryFind(factKey(map.partition, callee))
    if method == null
    {
        return false
    }

    let name = body.program.names.get(method.value)
    let args = tree.childList(node, Slot.CallExpr.Arguments)
    var delta: s32
    return (name == "clampedIndex" or name == "wrappedIndex" or name == "mirroredIndex") and
           gridField(body, callee, map.index, name) and
           args.count == 2 and
           neighborDelta(body, args[0], ref delta) and
           neighborDelta(body, args[1], ref delta)
}

private func autoInput(body: *Body, array: NodeId, map: *AutoMap)->AutoOperand
{
    if named(body, array, map.source)
    {
        map.sourceRead = true
        return .Element
    }

    if map.second != 0 and named(body, array, map.second)
    {
        map.secondRead = true
        return .Element
    }

    return .Invalid
}

private func autoOperand(body: *Body, node: NodeId, map: *AutoMap, depth = 0_u32)->AutoOperand
{
    if depth >= 64
    {
        return .Invalid
    }

    let tree = body.tree()
    var literal: Operand
    if not map.floating and coefficient(body, node, ref literal)
    {
        return .Literal
    }

    switch tree.kindOf(node)
    {
    case .ParenExpr:
        return autoOperand(body, tree.child(node, Slot.ParenExpr.Value), map, depth + 1)

    case .Identifier:
        if map.locals.contains(body.nameOf(node))
        {
            return .Element
        }

        return map.scalar != 0 and named(body, node, map.scalar) ? AutoOperand.Scalar : AutoOperand.Invalid

    case .IndexExpr:
        let array = tree.child(node, Slot.IndexExpr.Value)
        if not autoIndex(body, tree.child(node, Slot.IndexExpr.Index), map)
        {
            return .Invalid
        }

        return autoInput(body, array, map)

    case .CallExpr:
        // Only a resolved runtime sample with literal offsets and border
        // value is total and has no observable argument evaluation.
        if not map.grid or map.volume or not map.floating or not body.isStrictFloat
        {
            return .Invalid
        }

        let callee = tree.child(node, Slot.CallExpr.Callee)
        let method = body.program.gridReads.tryFind(factKey(map.partition, callee))
        let args   = tree.childList(node, Slot.CallExpr.Arguments)
        var delta: s32
        var bits: u32
        if method == null or body.program.names.get(method.value) != "sampleOr" or
           not gridField(body, callee, map.index, "sampleOr") or args.count != 4 or
           not neighborDelta(body, args[1], ref delta) or not neighborDelta(body, args[2], ref delta) or
           not borderLiteralBits(body, args[3], ref bits)
        {
            return .Invalid
        }

        return autoInput(body, args[0], map)

    case .BinaryExpr:
        let op = body.operatorOf(node)
        // The native closure inherits its enclosing function's arithmetic contract.
        // Copies need no annotation. An expression must round after each operation.
        let allowed = map.floating ? body.isStrictFloat and (op == .SymPlus or op == .SymMinus or op == .SymAsterisk)
                      : op == .SymAmpersand or op == .SymPipe or op == .SymCircumflex
        if tree.node(node).modifiers != 0 or not allowed
        {
            return .Invalid
        }

        let a = autoOperand(body, tree.child(node, Slot.BinaryExpr.Left), map, depth + 1)
        let b = autoOperand(body, tree.child(node, Slot.BinaryExpr.Right), map, depth + 1)
        if a == .Invalid or b == .Invalid or (a == .Literal and b == .Literal)
        {
            return .Invalid
        }

        return a == .Element or b == .Element ? AutoOperand.Element : AutoOperand.Scalar

    default:
        return .Invalid
    }
}

private func matchesAutoMap(body: *Body, bindings: [..] const NodeId, expression: NodeId, target, index, source, second, scalar: NameId, grid, volume: bool, partition: u32, floating: bool)->bool
{
    let tree = body.tree()
    var map  = AutoMap{index, source, second, scalar, grid, partition, floating: floating, volume: volume}
    let lane = floating ? TokenKind.TypeF32 : TokenKind.TypeU32
    for node in bindings
    {
        if tree.kindOf(node) != .SingleVarDecl or
           tree.node(node).flags != NodeFlag.VarLet or
           tree.node(node).modifiers != 0
        {
            return false
        }

        // Every inferred local must depend on an input element, so it remains
        // the expected type. Floating maps admit no implicit literal conversions.
        let name = body.program.nameOf(body.unit, tree.child(node, Slot.SingleVarDecl.Name))
        let type = tree.child(node, Slot.SingleVarDecl.Type)
        let init = tree.child(node, Slot.SingleVarDecl.Init)
        if name == 0 or
           name == target or
           name == index or
           name == scalar or
           name == source or
           name == second or
           map.locals.contains(name) or
           (type != 0 and (tree.kindOf(type) != .BuiltinType or body.operatorOf(type) != lane)) or
           init == 0 or
           autoOperand(body, init, ref map) != .Element
        {
            return false
        }

        map.locals.add(name, true)
    }

    // Reject a missing input before invoking the forced kernel builder. A
    // failed probe must never add a device diagnostic to a native loop.
    return autoOperand(body, expression, ref map) == .Element and
           map.sourceRead and
           (second == 0 or map.secondRead)
}

func tryAutoRange(body: *Body, node, lambda: NodeId, low, high: Operand, captured: [..] const Operand, width, height, depth: IrValue, partition: u32)->IrValue
{
    var target, source, second, scalar: RangeCapture
    let grid = width != NoValue
    let volume = depth != NoValue
    let floating = captured.count != 0 and
                   (captured[0].type == Native.F32 or
                    (body.typeOf(captured[0].type).kind == .Array and body.typeOf(captured[0].type).element == Native.F32))
    let element = floating ? Native.F32 : Native.U32
    let supportsPair = grid or floating
    if (volume and not floating) or
       not matchRangeCaptures(body, lambda, captured, ref target, ref source, ref second, ref scalar, element) or
       (second.name != 0 and not supportsPair) or
       (floating and source.name == 0)
    {
        return NoValue
    }

    let tree       = body.tree()
    let program    = body.program
    let block      = tree.child(lambda, Slot.ClosureExpr.Body)
    let loop       = tree.childList(block, Slot.EmbeddedBlock.Children)[0]
    let names      = tree.childList(loop, Slot.ForStmt.Names)
    let inner      = tree.child(loop, Slot.ForStmt.Body)
    let statements = tree.childList(inner, Slot.EmbeddedBlock.Children)
    if names.count != 1 or statements.count == 0
    {
        return NoValue
    }

    let iteration = program.nameOf(body.unit, names[0])
    let store     = statements[statements.count - 1]
    if not writesElement(body, store, target.name, iteration, grid)
    {
        return NoValue
    }

    let transform  = source.name != 0
    let bindings   = statements[until statements.count - 1]
    let expression = tree.child(store, Slot.AssignStmt.Right)
    var base, factor: Operand
    if transform
    {
        if program.quiet != 0 or
           program.machine.isDevice or
           not matchesAutoMap(body, bindings, expression, target.name, iteration, source.name, second.name, scalar.name, grid, volume, partition, floating)
        {
            return NoValue
        }
    }
    else if grid or bindings.count != 0 or not matchFill(body, store, iteration, ref base, ref factor)
    {
        return NoValue
    }

    discard loadContext(program)
    let service = volume and second.name != 0 ? "__parallelTryAutoFloatBinaryVolumeTransform"
                  : volume ? "__parallelTryAutoFloatVolumeTransform"
                  : floating and grid and second.name != 0 ? "__parallelTryAutoFloatBinaryGridTransform"
                  : floating and grid ? "__parallelTryAutoFloatGridTransform"
                  : floating and second.name != 0 ? "__parallelTryAutoFloatBinaryTransform"
                  : floating ? "__parallelTryAutoFloatTransform"
                  : second.name != 0 ? "__parallelTryAutoBinaryGridTransform"
                  : grid ? "__parallelTryAutoGridTransform" : transform ? "__parallelTryAutoTransform" : "__parallelTryAutoFill"
    let symbol = program.find(runtimeScope(program), program.names.intern(service))
    if symbol == 0 or program.symbols[symbol].kind != .Function
    {
        return NoValue
    }

    let index = program.symbols[symbol].index
    resolveSignature(program, index)
    let values = convert(body, target.value, program.types.sliceOf(element), target.node)
    if values.isError()
    {
        return NoValue
    }

    let inclusive = Operand.constant(Native.Bool, tree.node(node).flags & NodeFlag.ParallelInclusive != 0 ? 1 : 0)
    if transform
    {
        let input = convert(body, source.value, program.types.sliceOf(element, .Const), source.node)
        if input.isError()
        {
            return NoValue
        }

        var inputs = KernelInputs{owner: partition, index: iteration, source: source.name, second: second.name, scalar: scalar.name, floating: floating}
        let shader = rangeKernel(body, node, expression, bindings, target.name, ref inputs, grid, volume)
        if shader.isError()
        {
            return NoValue
        }

        let argument = scalar.name == 0 ? Operand.constant(element, 0) : scalar.value
        if second.name != 0
        {
            let other = convert(body, second.value, program.types.sliceOf(element, .Const), second.node)
            if other.isError()
            {
                return NoValue
            }

            if not grid
            {
                let call = emitCall(body, .Call, targetOf(program, index), [shader, values, input, other, low, high, inclusive], Native.Bool, {}, node)
                return body.scalar(call)
            }

            let columns = Operand.value(Native.U32, width)
            let rows    = Operand.value(Native.U32, height)
            if volume
            {
                let layers = Operand.value(Native.U32, depth)
                let placed = emitCall(body, .Call, targetOf(program, index), [shader, values, input, other, columns, rows, layers], Native.Bool, {}, node)
                return body.scalar(placed)
            }

            let placed = emitCall(body, .Call, targetOf(program, index), [shader, values, input, other, columns, rows], Native.Bool, {}, node)
            return body.scalar(placed)
        }

        if grid
        {
            let columns = Operand.value(Native.U32, width)
            let rows    = Operand.value(Native.U32, height)
            if volume
            {
                let layers = Operand.value(Native.U32, depth)
                let placed = emitCall(body, .Call, targetOf(program, index), [shader, values, input, columns, rows, layers, argument], Native.Bool, {}, node)
                return body.scalar(placed)
            }

            let placed = emitCall(body, .Call, targetOf(program, index), [shader, values, input, columns, rows, argument], Native.Bool, {}, node)
            return body.scalar(placed)
        }

        let result = emitCall(body, .Call, targetOf(program, index), [shader, values, input, low, high, inclusive, argument], Native.Bool, {}, node)
        return body.scalar(result)
    }

    let placed = emitCall(body, .Call, targetOf(program, index), [values, low, high, base, factor, inclusive], Native.Bool, {}, node)
    return body.scalar(placed)
}

// The parser wraps the actual iteration in a one-loop range closure. Check that the only
// write is to this iteration's element or reduction. No expression is evaluated again here.
func lowerDeviceRange(body: *Body, node, lambda: NodeId, low, high: Operand, captured: [..] const Operand, width, height, depth: IrValue, partition: u32)
{
    let program   = body.program
    let tree      = body.tree()
    var target, source, second, scalar: RangeCapture
    let grid      = width != NoValue
    let volume    = depth != NoValue
    var reduction = ReductionOp.Invalid
    let captures  = tree.childList(lambda, Slot.ClosureExpr.Captures)
    for capture, i in captures where tree.node(capture).flags & NodeFlag.CaptureReduce != 0
    {
        reduction = reductionOp(body, tree.child(capture, Slot.ClosureArgument.Alias))
        if grid or
           (reduction != .Add and reduction != .Min and reduction != .Max) or
           captures.count != 2 or
           captured.count != 2 or
           not matchReduction(body, captures[i], captured[i], captures[1 - i], captured[1 - i], ref target, ref source)
        {
            discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a numeric range, one u32 reduction with '+', 'min' or 'max' and one 'const' u32 array"})
            return
        }

        break
    }

    // Every capture of a floating transform has the same element type, in any order.
    var floating = reduction == .Invalid and
                   captured.count != 0 and
                   (captured[0].type == Native.F32 or
                    (body.typeOf(captured[0].type).kind == .Array and body.typeOf(captured[0].type).element == Native.F32))

    // A SIMD type itself is represented as an array. Match only a fixed array
    // of vectors here, so a captured vector may precede the input or destination.
    var lanes = 1_u32
    if not grid and reduction == .Invalid
    {
        for value in captured where body.typeOf(value.type).kind == .Array and isVector(program, body.typeOf(value.type).element)
        {
            let item = body.typeOf(body.typeOf(value.type).element)
            if item.count < 2 or item.count > 4
            {
                discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a two-, three- or four-lane vector of u32 or f32"})
                return
            }

            if item.count == 3 and (item.size != 12 or item.align != 4)
            {
                discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a packed three-lane element of 12 bytes aligned to four bytes"})
                return
            }

            lanes    = cast(u32, item.count)
            floating = item.element == Native.F32
            break
        }
    }

    let vector  = lanes != 1
    let signedWord = not grid and not vector and reduction == .Invalid and captured.count != 0 and
                     (captured[0].type == Native.S32 or
                      (body.typeOf(captured[0].type).kind == .Array and body.typeOf(captured[0].type).element == Native.S32))
    let lane    = floating ? Native.F32 : signedWord ? Native.S32 : Native.U32
    let element = vector ? program.types.arrayOf(lane, lanes, .Simd) : lane
    let valid   = reduction != .Invalid or matchRangeCaptures(body, lambda, captured, ref target, ref source, ref second, ref scalar, element)
    if vector and (not valid or source.name == 0 or second.name != 0)
    {
        let what = floating ? Format.toString("one 'ref' and one 'const' array of '#simd [%] f32' and optionally one vector of that type", lanes)
                   : Format.toString("one 'ref' and one 'const' array of '#simd [%] u32' and optionally one mask of that type", lanes)
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", what})
        return
    }

    if signedWord and (not valid or source.name == 0)
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "one 'ref' s32 array and either two 'const' s32 inputs or one input and an optional s32 value"})
        return
    }

    if floating and (not valid or source.name == 0)
    {
        let what = grid ? "one 'ref' f32 grid and either two 'const' f32 inputs or one input and an optional f32 value"
                   : "one 'ref' f32 array and either two 'const' f32 inputs or one input and an optional f32 value"
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", what})
        return
    }

    if volume and not floating and (not valid or second.name != 0)
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "one 'ref' u32 volume destination, optionally a 'const' u32 input and one u32 value with that input"})
        return
    }

    if not valid
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "one 'ref' u32 array, optionally one or two 'const' u32 inputs or one input and one u32 value"})
        return
    }

    let block      = tree.child(lambda, Slot.ClosureExpr.Body)
    let loop       = tree.childList(block, Slot.EmbeddedBlock.Children)[0]
    let names      = tree.childList(loop, Slot.ForStmt.Names)
    let inner      = tree.child(loop, Slot.ForStmt.Body)
    let statements = tree.childList(inner, Slot.EmbeddedBlock.Children)
    if reduction != .Invalid
    {
        if names.count != 1 or
           statements.count != 1 or
           not joinsElement(body, statements[0], target.name, source.name, program.nameOf(body.unit, names[0]), reduction)
        {
            let what = reduction == .Add ? "one checked 'sum += input[i]' using the loop index"
                       : reduction == .Min ? "one 'total = Swag.min(total, input[i])' using the loop index"
                       : "one 'total = Swag.max(total, input[i])' using the loop index"
            discard body.reject(.SemaErrParallelGpu, inner, {"what", what})
            return
        }

        lowerDeviceReduction(body, node, low, high, target, source, reduction)
        return
    }

    if names.count != 1 or
       statements.count == 0 or
       not writesElement(body, statements[statements.count - 1], target.name, program.nameOf(body.unit, names[0]), grid)
    {
        discard body.reject(.SemaErrParallelGpu, inner, {"what", grid ? "one assignment to the captured array at cell.index" : "one assignment to the captured array at the loop index"})
        return
    }

    // The shared affine shader can check its result against the actual end at run time.
    var base, factor: Operand
    let iteration = program.nameOf(body.unit, names[0])
    let affine    = statements.count == 1 and
                    not grid and
                    source.name == 0 and
                    matchFill(body, statements[0], iteration, ref base, ref factor)
    let values = convert(body, target.value, program.types.sliceOf(element), target.node)
    if values.isError()
    {
        return
    }

    discard loadContext(program)
    let transform      = source.name != 0
    let transformEntry = signedWord and second.name != 0 ? "__parallelSignedBinaryTransform"
                         : signedWord ? "__parallelSignedTransform"
                         : second.name != 0 and floating ? "__parallelFloatBinaryTransform"
                         : second.name != 0 ? "__parallelBinaryTransform"
                         : lanes == 2 and floating ? "__parallelF32x2Transform"
                         : lanes == 2 ? "__parallelU32x2Transform"
                         : lanes == 3 and floating ? "__parallelF32x3Transform"
                         : lanes == 3 ? "__parallelU32x3Transform"
                         : vector and floating ? "__parallelF32x4Transform"
                         : vector ? "__parallelU32x4Transform"
                         : floating ? "__parallelFloatTransform"
                         : "__parallelTransform"
    let rangeEntry = affine ? "__parallelFill" : transform ? transformEntry : "__parallelKernel"
    let gridEntry  = second.name != 0 and floating ? "__parallelFloatBinaryGridTransform"
                     : second.name != 0 ? "__parallelBinaryGridTransform"
                     : floating ? "__parallelFloatGridTransform" : transform ? "__parallelGridTransform" : "__parallelGridKernel"
    let volumeEntry = floating and second.name != 0 ? "__parallelFloatBinaryVolumeTransform"
                      : floating ? "__parallelFloatVolumeTransform" : transform ? "__parallelVolumeTransform" : "__parallelVolumeKernel"
    let entry       = volume ? volumeEntry : grid ? gridEntry : rangeEntry
    let symbol      = program.find(runtimeScope(program), program.names.intern(entry))
    if symbol == 0
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a runtime with device range support"})
        return
    }

    let index = program.symbols[symbol].index
    resolveSignature(program, index)
    let inclusive = Operand.constant(Native.Bool, tree.node(node).flags & NodeFlag.ParallelInclusive != 0 ? 1 : 0)
    if affine
    {
        discard emitCall(body, .Call, targetOf(program, index), [values, low, high, base, factor, inclusive], Native.Void, {}, node, errorState(body))
        return
    }

    let expression = tree.child(statements[statements.count - 1], Slot.AssignStmt.Right)
    let bindings   = statements[until statements.count - 1]
    let count      = body.typeOf(target.value.type).count
    var inputs     = KernelInputs{owner: partition, index: iteration, source: source.name, second: second.name, scalar: scalar.name, floating: floating, signedWord: signedWord, lanes: lanes}
    inputs.last = Math.min(count == 0 ? 0_u64 : count - 1, cast(u64, Swag.U32.Max))
    let shader = rangeKernel(body, node, expression, bindings, target.name, ref inputs, grid, volume)
    if shader.isError()
    {
        return
    }

    if transform
    {
        let input = convert(body, source.value, program.types.sliceOf(element, .Const), source.node)
        if input.isError()
        {
            return
        }

        if second.name != 0
        {
            let other = convert(body, second.value, program.types.sliceOf(element, .Const), second.node)
            if other.isError()
            {
                return
            }

            if grid
            {
                let columns = Operand.value(Native.U32, width)
                let rows    = Operand.value(Native.U32, height)
                if volume
                {
                    let layers = Operand.value(Native.U32, depth)
                    discard emitCall(body, .Call, targetOf(program, index), [shader, values, input, other, columns, rows, layers], Native.Void, {}, node, errorState(body))
                }
                else
                {
                    discard emitCall(body, .Call, targetOf(program, index), [shader, values, input, other, columns, rows], Native.Void, {}, node, errorState(body))
                }
            }
            else
            {
                discard emitCall(body, .Call, targetOf(program, index), [shader, values, input, other, low, high, inclusive], Native.Void, {}, node, errorState(body))
            }

            return
        }

        // A vector is passed by address, even for the implicit zero value.
        let argument = scalar.name != 0 ? scalar.value
                       : vector ? Operand.data(element, program.addData(body.typeOf(element).size, body.typeOf(element).align))
                       : Operand.constant(element, 0)
        if grid
        {
            let columns = Operand.value(Native.U32, width)
            let rows    = Operand.value(Native.U32, height)
            if volume
            {
                let layers = Operand.value(Native.U32, depth)
                discard emitCall(body, .Call, targetOf(program, index), [shader, values, input, columns, rows, layers, argument], Native.Void, {}, node, errorState(body))
            }
            else
            {
                discard emitCall(body, .Call, targetOf(program, index), [shader, values, input, columns, rows, argument], Native.Void, {}, node, errorState(body))
            }
        }
        else
        {
            discard emitCall(body, .Call, targetOf(program, index), [shader, values, input, low, high, inclusive, argument], Native.Void, {}, node, errorState(body))
        }
    }
    else if grid
    {
        let columns = Operand.value(Native.U32, width)
        let rows    = Operand.value(Native.U32, height)
        if volume
        {
            let layers = Operand.value(Native.U32, depth)
            discard emitCall(body, .Call, targetOf(program, index), [shader, values, columns, rows, layers], Native.Void, {}, node, errorState(body))
        }
        else
        {
            discard emitCall(body, .Call, targetOf(program, index), [shader, values, columns, rows], Native.Void, {}, node, errorState(body))
        }
    }
    else
    {
        discard emitCall(body, .Call, targetOf(program, index), [shader, values, low, high, inclusive], Native.Void, {}, node, errorState(body))
    }
}

// A reduction joins one value to the initial value. Accept only the exact
// operation implemented by the provider. The order of the two captures is immaterial.
private func matchReduction(body: *Body, reduction: NodeId, total: Operand, input: NodeId, array: Operand, target, source: *RangeCapture)->bool
{
    let tree       = body.tree()
    let sum        = tree.child(reduction, Slot.ClosureArgument.Value)
    let values     = tree.child(input, Slot.ClosureArgument.Value)
    let outputName = tree.kindOf(sum) == .MemberAccessExpr ? tree.child(sum, Slot.MemberAccessExpr.Name) : sum
    let inputName  = tree.kindOf(values) == .MemberAccessExpr ? tree.child(values, Slot.MemberAccessExpr.Name) : values
    if tree.kindOf(outputName) != .Identifier or
       total.kind != .Place or
       total.type != Native.U32 or
       tree.node(input).flags != NodeFlag.CaptureConst or
       tree.kindOf(inputName) != .Identifier or
       array.kind != .Place or
       body.typeOf(array.type).kind != .Array or
       body.typeOf(array.type).element != Native.U32
    {
        return false
    }

    let aliasToken = tree.child(input, Slot.ClosureArgument.Alias)
    deref target = {total, sum, body.nameOf(outputName)}
    deref source = {array, values, aliasToken == NoToken ? body.nameOf(inputName) : body.program.nameOf(body.unit, aliasToken)}
    return true
}

private func joinsElement(body: *Body, statement: NodeId, target, source, index: NameId, reduction: ReductionOp)->bool
{
    let tree = body.tree()
    if tree.kindOf(statement) != .AssignStmt or
       body.operatorOf(statement) != (reduction == .Add ? TokenKind.SymPlusEqual : TokenKind.SymEqual) or
       tree.node(statement).modifiers != 0 or
       not named(body, tree.child(statement, Slot.AssignStmt.Left), target)
    {
        return false
    }

    let right = tree.child(statement, Slot.AssignStmt.Right)
    let value = reduction == .Add ? right : extremeArgument(body, right, target, reduction)
    return value != 0 and
           tree.kindOf(value) == .IndexExpr and
           named(body, tree.child(value, Slot.IndexExpr.Value), source) and
           named(body, tree.child(value, Slot.IndexExpr.Index), index)
}

private func lowerDeviceReduction(body: *Body, node: NodeId, low, high: Operand, target, source: RangeCapture, reduction: ReductionOp)
{
    let program = body.program
    let tree    = body.tree()
    let input   = convert(body, source.value, program.types.sliceOf(Native.U32, .Const), source.node)
    if input.isError()
    {
        return
    }

    discard loadContext(program)
    let symbol = program.find(runtimeScope(program), program.names.intern(reduction == .Add ? "__parallelSum" : "__parallelExtreme"))
    if symbol == 0
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a runtime with device reduction support"})
        return
    }

    let index = program.symbols[symbol].index
    resolveSignature(program, index)
    let total     = Operand.value(program.types.pointerTo(Native.U32), body.addressOf(target.value))
    let inclusive = Operand.constant(Native.Bool, tree.node(node).flags & NodeFlag.ParallelInclusive != 0 ? 1 : 0)
    if reduction == .Add
    {
        discard emitCall(body, .Call, targetOf(program, index), [total, input, low, high, inclusive], Native.Void, {}, node, errorState(body))
    }
    else
    {
        let isMax = Operand.constant(Native.Bool, reduction == .Max ? 1 : 0)
        discard emitCall(body, .Call, targetOf(program, index), [total, input, low, high, inclusive, isMax], Native.Void, {}, node, errorState(body))
    }
}

private func gridField(body: *Body, node: NodeId, index: NameId, field: string)->bool
{
    let tree = body.tree()
    return tree.kindOf(node) == .MemberAccessExpr and
           named(body, tree.child(node, Slot.MemberAccessExpr.Left), index) and
           named(body, tree.child(node, Slot.MemberAccessExpr.Name), body.program.names.intern(field))
}

private func flatIndex(body: *Body, node: NodeId, index: NameId, grid: bool)->bool
{
    return grid ? gridField(body, node, index, "index") : named(body, node, index)
}

private func writesElement(body: *Body, store: NodeId, target, index: NameId, grid: bool)->bool
{
    let tree = body.tree()
    if tree.kindOf(store) != .AssignStmt or
       body.operatorOf(store) != .SymEqual or
       tree.node(store).modifiers != 0
    {
        return false
    }

    let left = tree.child(store, Slot.AssignStmt.Left)
    return tree.kindOf(left) == .IndexExpr and
           named(body, tree.child(left, Slot.IndexExpr.Value), target) and
           flatIndex(body, tree.child(left, Slot.IndexExpr.Index), index, grid)
}

private func matchFill(body: *Body, store: NodeId, index: NameId, base, factor: *Operand)->bool
{
    let tree = body.tree()
    let sum  = tree.child(store, Slot.AssignStmt.Right)
    if tree.kindOf(sum) != .BinaryExpr or
       body.operatorOf(sum) != .SymPlus or
       tree.node(sum).modifiers != 0
    {
        return false
    }

    let product = tree.child(sum, Slot.BinaryExpr.Right)
    if tree.kindOf(product) != .BinaryExpr or
       body.operatorOf(product) != .SymAsterisk or
       tree.node(product).modifiers != 0
    {
        return false
    }

    let converted = tree.child(product, Slot.BinaryExpr.Right)
    if tree.kindOf(converted) != .CastExpr or tree.node(converted).modifiers != 0
    {
        return false
    }

    let type = tree.child(converted, Slot.CastExpr.Type)
    return tree.kindOf(type) == .BuiltinType and
           body.operatorOf(type) == .TypeU32 and
           named(body, tree.child(converted, Slot.CastExpr.Value), index) and
           coefficient(body, tree.child(sum, Slot.BinaryExpr.Left), base) and
           coefficient(body, tree.child(product, Slot.BinaryExpr.Left), factor)
}

private func named(body: *Body, node: NodeId, name: NameId)->bool
{
    let tree = body.tree()
    return tree.kindOf(node) == .Identifier and body.program.nameOf(body.unit, tree.node(node).token) == name
}

private func coefficient(body: *Body, node: NodeId, value: *Operand)->bool
{
    let tree    = body.tree()
    var literal = node
    if tree.kindOf(node) == .SuffixLiteral
    {
        let type = tree.child(node, Slot.SuffixLiteral.Suffix)
        if tree.kindOf(type) != .BuiltinType or body.operatorOf(type) != .TypeU32
        {
            return false
        }

        literal = tree.child(node, Slot.SuffixLiteral.Literal)
    }

    var number: WideInteger
    if not kernelInteger(body, literal, ref number) or not number.fits(.U32)
    {
        return false
    }

    deref value = Operand.constant(Native.U32, number.magnitude)
    return true
}

private func kernelInteger(body: *Body, node: NodeId, number: *WideInteger)->bool
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    return (kind == .IntegerLiteral or kind == .HexaLiteral or kind == .BinaryLiteral) and
           parseInteger(body.program.tokenText(body.unit, tree.node(node).token), number)
}

// The sign belongs to the literal for range checking. In particular the
// magnitude of -2147483648_s32 does not fit in a positive signed word.
private func signedLiteralBits(body: *Body, node: NodeId, bits: *u32)->bool
{
    let tree = body.tree()
    let negative = tree.kindOf(node) == .UnaryExpr and body.operatorOf(node) == .SymMinus and tree.node(node).modifiers == 0
    var literal = negative ? insideParens(tree, tree.child(node, Slot.UnaryExpr.Value)) : node
    if tree.kindOf(literal) == .SuffixLiteral
    {
        let type = tree.child(literal, Slot.SuffixLiteral.Suffix)
        if tree.kindOf(type) != .BuiltinType or body.operatorOf(type) != .TypeS32
        {
            return false
        }

        literal = tree.child(literal, Slot.SuffixLiteral.Literal)
    }

    var number: WideInteger
    if not kernelInteger(body, literal, ref number)
    {
        return false
    }

    if negative
    {
        number = number.negated()
    }
    if not number.fits(.S32)
    {
        return false
    }

    deref bits = cast #wrap(u32, number.toBits())
    return true
}

// Generate a real shader entry point over the runtime's sliced output view. The extra lanes
// of the final workgroup never compute an address or run the user's arithmetic.
private func rangeKernel(body: *Body, loop, node: NodeId, bindings: [..] const NodeId, target: NameId, inputs: *KernelInputs, grid, volume: bool)->Operand
{
    var module = IrModule{arch: .SpirV}
    let device = ref module.device
    device.layouts.add(IrLayout{kind: .Scalar, type: .I32, size: 4})
    let source   = inputs.source
    let scalar   = inputs.scalar
    let floating = inputs.floating
    let binary   = inputs.second != 0

    // A volume adds depth before the source descriptor. The manifest and the
    // generated loads must use identical offsets for every push variant.
    let sourceOffset = volume ? 16_u32 : 12_u32
    let extraOffset  = sourceOffset + 4
    let members      = sourceOffset / 4 + (source != 0 ? 1_u32 : 0_u32) + (scalar != 0 or binary ? 1_u32 : 0_u32)
    let size         = inputs.lanes > 1 and scalar != 0 ? extraOffset + 4 * inputs.lanes : members * 4

    let floatPairPush   = scalar != 0 ? "ParallelF32x2TransformScalarPush" : "ParallelF32x2TransformPush"
    let pairPush        = scalar != 0 ? "ParallelU32x2TransformScalarPush" : "ParallelU32x2TransformPush"
    let floatTriplePush = scalar != 0 ? "ParallelF32x3TransformScalarPush" : "ParallelF32x3TransformPush"
    let triplePush      = scalar != 0 ? "ParallelU32x3TransformScalarPush" : "ParallelU32x3TransformPush"
    let floatVectorPush = scalar != 0 ? "ParallelF32x4TransformScalarPush" : "ParallelF32x4TransformPush"
    let vectorPush      = scalar != 0 ? "ParallelU32x4TransformScalarPush" : "ParallelU32x4TransformPush"
    let rangePush       = scalar != 0 ? "ParallelTransformScalarPush" : source != 0 ? "ParallelTransformPush" : "ParallelKernelPush"
    let floatPush       = scalar != 0 ? "ParallelFloatTransformScalarPush" : "ParallelFloatTransformPush"
    let floatGridPush   = scalar != 0 ? "ParallelFloatGridTransformScalarPush" : "ParallelFloatGridTransformPush"
    let gridPush        = scalar != 0 ? "ParallelGridTransformScalarPush" : source != 0 ? "ParallelGridTransformPush" : "ParallelGridPush"
    let floatVolumePush = scalar != 0 ? "ParallelFloatVolumeTransformScalarPush" : "ParallelFloatVolumeTransformPush"
    let volumePush      = scalar != 0 ? "ParallelVolumeTransformScalarPush" : source != 0 ? "ParallelVolumeTransformPush" : "ParallelVolumePush"
    let signedPush      = scalar != 0 ? "ParallelSignedTransformScalarPush" : "ParallelSignedTransformPush"
    let name            = inputs.signedWord and binary ? "ParallelSignedBinaryTransformPush"
                          : inputs.signedWord ? signedPush
                          : binary and volume and floating ? "ParallelFloatBinaryVolumeTransformPush"
                          : binary and grid and floating ? "ParallelFloatBinaryGridTransformPush"
                          : binary and grid ? "ParallelBinaryGridTransformPush"
                          : binary and floating ? "ParallelFloatBinaryTransformPush"
                          : binary ? "ParallelBinaryTransformPush"
                          : inputs.lanes == 2 and floating ? floatPairPush
                          : inputs.lanes == 2 ? pairPush
                          : inputs.lanes == 3 and floating ? floatTriplePush
                          : inputs.lanes == 3 ? triplePush
                          : inputs.lanes > 1 and floating ? floatVectorPush
                          : inputs.lanes > 1 ? vectorPush
                          : floating and volume ? floatVolumePush
                          : floating and grid ? floatGridPush
                          : floating ? floatPush
                          : volume ? volumePush
                          : grid ? gridPush : rangePush
    device.layouts.add(IrLayout{kind: .Structure, size: size, count: members, name: name})

    // Descriptor indices and range bounds remain integer words in every layout.
    let lane    = floating ? IrType.F32 : IrType.I32
    let element = inputs.lanes > 1 ? vectorTypeOf(lane, inputs.lanes) : lane
    let layout  = floating or inputs.lanes > 1 ? 2_u32 : 0_u32
    if inputs.lanes > 1
    {
        // Preserve the host stride in reflection. A three-lane element has
        // scalar alignment and is split into words by the SPIR-V backend.
        device.layouts.add(IrLayout{kind: .Vector, type: lane, count: inputs.lanes, size: 4 * inputs.lanes})
    }
    else if floating
    {
        device.layouts.add(IrLayout{kind: .Scalar, type: .F32, size: 4})
    }

    device.members.add(IrLayoutMember{"values", 0, 0})
    device.members.add(IrLayoutMember{grid ? "width" : "count", 4, 0})
    device.members.add(IrLayoutMember{grid ? "height" : "first", 8, 0})
    device.resources.add(IrResource{kind: .Buffer, set: 0, binding: 2, layout: layout})
    if volume
    {
        device.members.add(IrLayoutMember{"depth", 12, 0})
    }

    if source != 0
    {
        device.members.add(IrLayoutMember{binary ? "left" : "source", sourceOffset, 0})
        device.resources.add(IrResource{kind: .ReadBuffer, set: 0, binding: 2, layout: layout})
    }

    if binary
    {
        device.members.add(IrLayoutMember{"right", extraOffset, 0})
        device.resources.add(IrResource{kind: .ReadBuffer, set: 0, binding: 2, layout: layout})
    }

    if scalar != 0
    {
        device.members.add(IrLayoutMember{"scalar", extraOffset, layout})
    }

    var shader = IrShader{stage: .Compute, workgroup: [64, 1, 1], strictFloat32: floating}
    if volume
    {
        shader.workgroup = [4, 4, 4]
    }
    else if grid
    {
        shader.workgroup = [8, 8, 1]
    }

    shader.parameters.add(IrShaderParameter{.Constants, 1, 0})
    device.shaders.add(#move shader)

    var builder: FunctionBuilder
    builder.start(Format.toString("__parallel_%_%_%", body.unit, node, body.program.shaderCode.count), .Void)
    let push = builder.newValue(.I64)
    builder.target.paramCount    = 1
    builder.target.isStrictFloat = floating
    let ids = builder.newValue(.I32x3)
    builder.emit({op: .Compute, type: .I32x3, dst: ids, a: NoValue, detail: cast(u8, IrDeviceCall.GlobalInvocationId)})
    let x = builder.newValue(.I32)
    builder.emit({op: .Extract, type: .I32, dst: x, a: ids, b: NoValue})
    let run   = builder.addBlock()
    let done  = builder.addBlock()
    let width = builder.load(.I32, push, 4)
    builder.branch(builder.compare(.LtU, .I32, x, width), run, done)
    builder.begin(run)

    let upper = builder.load(.I32, push, 8)
    if grid
    {
        // Guard each axis before flattening so an extra column can never reach the next row.
        let y = builder.newValue(.I32)
        builder.emit({op: .Extract, type: .I32, dst: y, a: ids, b: NoValue, detail: 1})
        let cell = builder.addBlock()
        builder.branch(builder.compare(.LtU, .I32, y, upper), cell, done)
        builder.begin(cell)
        inputs.push   = push
        inputs.width  = width
        inputs.height = upper
        inputs.x      = x
        inputs.y      = y
        var row = y
        if volume
        {
            let z = builder.newValue(.I32)
            builder.emit({op: .Extract, type: .I32, dst: z, a: ids, b: NoValue, detail: 2})
            let voxel = builder.addBlock()
            let depth = builder.load(.I32, push, 12)
            builder.branch(builder.compare(.LtU, .I32, z, depth), voxel, done)
            builder.begin(voxel)
            inputs.z = z
            row      = builder.compute(.Add, .I32, builder.compute(.Mul, .I32, z, upper), y)
        }

        inputs.id = builder.compute(.Add, .I32, builder.compute(.Mul, .I32, row, width), x)
    }
    else
    {
        // The host checked that first + count - 1 fits in a u32.
        inputs.id = builder.compute(.Add, .I32, upper, x)
    }

    let local  = grid ? inputs.id : x
    let stride = cast(u64, inputs.lanes) * 4
    let offset = builder.compute(.Mul, .I64, builder.compute(.ExtendU, .I64, local), builder.constant(.I64, stride))
    if source != 0
    {
        let address = elementAddress(ref builder, push, offset, 1, sourceOffset)
        inputs.value = builder.load(element, address)
    }

    if binary
    {
        let address = elementAddress(ref builder, push, offset, 2, extraOffset)
        inputs.otherValue = builder.load(element, address)
    }

    if scalar != 0
    {
        inputs.parameter = builder.load(element, push, extraOffset)
    }

    for binding in bindings
    {
        if not kernelBinding(body, ref builder, binding, inputs, target)
        {
            return Operand.error()
        }
    }

    let computed = kernelValue(body, ref builder, node, inputs, 0)
    if computed.value == NoValue
    {
        return Operand.error()
    }

    if binary and (not inputs.used or not inputs.otherUsed)
    {
        return body.reject(.SemaErrParallelGpu, node, {"what", grid ? "a read from each captured grid input" : "an access to each captured input at the loop index"})
    }

    if source != 0 and not inputs.used
    {
        return body.reject(.SemaErrParallelGpu, node, {"what", grid ? "an access to the captured input at cell.index" : "an access to the captured input at the loop index"})
    }

    let output = elementAddress(ref builder, push, offset, 0, 0)
    builder.store(element, output, 0, computed.value)
    builder.begin(done)
    builder.leave()
    builder.finish()
    if floating and inputs.lanes > 1
    {
        // Vector operations carry their own rounding mark. Preserve it even
        // when a consumer could combine a multiply with the following add.
        roundFloats(builder.target.code.toSlice())
    }

    module.functions.add(#move builder.target)
    return kernelRecord(body, loop, ref module)
}

// All runtime views begin at the same absolute index. Each invocation uses a local byte offset.
private func elementAddress(builder: *FunctionBuilder, push, offset: IrValue, resource: u32, field: u64)->IrValue
{
    let table   = builder.load(.I32, push, field)
    let address = builder.newValue(.I64)
    builder.emit({op: .ResourceAddress, type: .I64, dst: address, a: table, b: NoValue, detail: resource})
    return builder.compute(.Add, .I64, address, offset)
}

private struct KernelInputs
{
    owner:      u32     // Partition or helper whose typed calls are read.
    push:       IrValue = NoValue
    width:      IrValue = NoValue
    height:     IrValue = NoValue
    index:      NameId
    id:         IrValue
    last:       u64
    source:     NameId
    value:      IrValue = NoValue
    used:       bool
    second:     NameId
    otherValue: IrValue = NoValue
    otherUsed:  bool
    scalar:     NameId
    parameter:  IrValue = NoValue
    x:          IrValue = NoValue
    y:          IrValue = NoValue
    z:          IrValue = NoValue
    floating:   bool
    signedWord: bool
    lanes:      u32 = 1
    active:     [4] u32     // Callee indices on this path, after evaluating actual arguments.
    level:      u32
    strict:     bool     // The selected helper itself promises to round after each floating operation.
    calls:      u32
    nodes:      u32
    locals:     HashTable!{NameId, KernelValue}
}

// A typed scalar computation. For u32, limit bounds the value over all legal iterations.
// A literal can be combined with the index or a computation that depends on it.
private struct KernelValue
{
    value:   IrValue = NoValue
    limit:   u64
    literal: bool
}

// Lower each initializer once, in source order, preserving its proven range alongside
// its SSA value. A local may only reference earlier bindings from the same straight-line body.
private func kernelBinding(body: *Body, builder: *FunctionBuilder, node: NodeId, inputs: *KernelInputs, target: NameId)->bool
{
    let tree = body.tree()
    if tree.kindOf(node) != .SingleVarDecl or
       tree.node(node).flags != NodeFlag.VarLet or
       tree.node(node).modifiers != 0
    {
        discard refuseKernel(body, node, inputs.level != 0 ? "only simple 'let' bindings before the helper return"
                             : "only simple 'let' bindings before the final assignment")
        return false
    }

    let type = tree.child(node, Slot.SingleVarDecl.Type)
    let init = tree.child(node, Slot.SingleVarDecl.Init)
    if inputs.lanes > 1 and (type != 0 or init == 0)
    {
        let what = Format.toString("an inferred '#simd [%] %' let binding", inputs.lanes, inputs.floating ? "f32" : "u32")
        discard refuseKernel(body, node, what)
        return false
    }

    let scalarType = inputs.floating ? TokenKind.TypeF32 : inputs.signedWord ? TokenKind.TypeS32 : TokenKind.TypeU32
    if init == 0 or (type != 0 and (tree.kindOf(type) != .BuiltinType or body.operatorOf(type) != scalarType))
    {
        discard refuseKernel(body, node, inputs.floating ? "an initialized 'let' binding of type f32"
                             : inputs.signedWord ? "an initialized 'let' binding of type s32"
                             : "an initialized 'let' binding of type u32")
        return false
    }

    let name = body.program.nameOf(body.unit, tree.child(node, Slot.SingleVarDecl.Name))
    if name == target or
       name == inputs.index or
       name == inputs.scalar or
       name == inputs.source or
       name == inputs.second or
       inputs.locals.contains(name)
    {
        discard refuseKernel(body, node, inputs.level != 0 ? "a local name distinct from the parameters and earlier bindings"
                             : "a local name distinct from the captures, the loop index and earlier bindings")
        return false
    }

    let value = kernelValue(body, builder, init, inputs, 0)
    if value.value == NoValue
    {
        return false
    }

    // An unsuffixed literal on its own can infer a different host type.
    let kind = tree.kindOf(insideParens(tree, init))
    // Every accepted signed literal fits the default s32 type, including
    // negative suffixed literals whose outer node is a unary minus.
    if not inputs.signedWord and type == 0 and value.literal and kind != .SuffixLiteral and kind != .Identifier
    {
        discard refuseKernel(body, init, inputs.floating ? "an '_f32' suffix or a 'f32' annotation for a literal binding" : "a '_u32' suffix or a 'u32' annotation for a literal binding")
        return false
    }

    inputs.locals.add(name, value)
    return true
}

private enum GridBorder: u8
{
    Clamp
    Wrap
    Mirror
}

private func neighborDelta(body: *Body, node: NodeId, delta: *s32)->bool
{
    let tree     = body.tree()
    let negative = tree.kindOf(node) == .UnaryExpr and body.operatorOf(node) == .SymMinus
    let amount   = negative ? tree.child(node, Slot.UnaryExpr.Value) : node
    var value: Operand
    if tree.kindOf(amount) != .IntegerLiteral or
       not coefficient(body, amount, ref value) or
       value.bits > 1
    {
        return false
    }

    deref delta = negative ? -cast(s32, value.bits) : cast(s32, value.bits)
    return true
}

// Only immediate neighbors are available on the device. Both axes have already
// passed their bounds guards, so stepping only when in range cannot wrap.
private func neighborAxis(body: *Body, builder: *FunctionBuilder, node: NodeId, position, extent: IrValue, border: GridBorder, inside: *IrValue)->IrValue
{
    var delta: s32
    if not neighborDelta(body, node, ref delta)
    {
        return NoValue
    }

    if delta == 0
    {
        return position
    }

    let negative = delta < 0
    let zero     = builder.constant(.I32, 0)
    let one      = builder.constant(.I32, 1)
    let last     = builder.compute(.Sub, .I32, extent, one)
    let canStep  = negative ? builder.compare(.LtU, .I32, zero, position)
                   : builder.compare(.LtU, .I32, position, last)
    deref inside = canStep
    let step = builder.compute(.Select, .I32, one, zero, canStep)
    let next = builder.compute(negative ? IrOp.Sub : IrOp.Add, .I32, position, step)
    if border == .Clamp
    {
        return next
    }

    var edge = negative ? last : zero
    if border == .Mirror
    {
        // Do not duplicate the border pixel. Both sides of the select must
        // remain valid even for a single row or column, where last is zero.
        let inward = builder.compute(.Select, .I32, one, zero, builder.compare(.LtU, .I32, zero, last))
        edge = negative ? inward : builder.compute(.Sub, .I32, last, inward)
    }

    return builder.compute(.Select, .I32, next, edge, canStep)
}

private func floatLiteralBits(body: *Body, node: NodeId, bits: *u32)->bool
{
    let tree = body.tree()
    var number = node
    if tree.kindOf(node) == .SuffixLiteral
    {
        let suffix = tree.child(node, Slot.SuffixLiteral.Suffix)
        if tree.kindOf(suffix) != .BuiltinType or body.operatorOf(suffix) != .TypeF32
        {
            return false
        }

        number = tree.child(node, Slot.SuffixLiteral.Literal)
    }

    var value: f64
    if tree.kindOf(number) != .FloatLiteral or
       not parseFloat(body.program.tokenText(body.unit, tree.node(number).token), ref value)
    {
        return false
    }

    deref bits = narrowBits(value)
    return true
}

private func borderLiteralBits(body: *Body, node: NodeId, bits: *u32)->bool
{
    let tree     = body.tree()
    let negative = tree.kindOf(node) == .UnaryExpr and body.operatorOf(node) == .SymMinus
    let amount   = negative ? tree.child(node, Slot.UnaryExpr.Value) : node
    if not floatLiteralBits(body, amount, bits)
    {
        return false
    }

    // Preserve a negative zero without subtracting from zero.
    if negative { deref bits ^= 0x8000_0000_u32 }
    return true
}

private func neighborValue(body: *Body, builder: *FunctionBuilder, call: NodeId, inputs: *KernelInputs, sample = false, right = false)->KernelValue
{
    let tree   = body.tree()
    let callee = tree.child(call, Slot.CallExpr.Callee)
    let args   = tree.childList(call, Slot.CallExpr.Arguments)
    let key    = factKey(inputs.owner, callee)
    if tree.kindOf(callee) != .MemberAccessExpr or
       not named(body, tree.child(callee, Slot.MemberAccessExpr.Left), inputs.index) or
       tree.kindOf(tree.child(callee, Slot.MemberAccessExpr.Name)) != .Identifier
    {
        return refuseKernel(body, call, "the GridIndex2.clampedIndex method on the loop cell")
    }

    let id      = body.nameOf(tree.child(callee, Slot.MemberAccessExpr.Name))
    let name    = body.program.names.get(id)
    let method  = body.program.gridReads.tryFind(key)
    var outside = NoValue
    var second  = right
    if sample
    {
        if args.count != 4 or method == null or method.value != id or name != "sampleOr"
        {
            return refuseKernel(body, call, "the GridIndex2.sampleOr method on the loop cell")
        }

        second = inputs.second != 0 and named(body, args[0], inputs.second)
        if not second and not named(body, args[0], inputs.source)
        {
            return refuseKernel(body, call, "the captured input as the first argument of sampleOr")
        }

        var literal: Operand
        if inputs.scalar != 0 and named(body, args[3], inputs.scalar)
        {
            outside = inputs.parameter
        }
        else if inputs.floating
        {
            var bits: u32
            if not borderLiteralBits(body, args[3], ref bits)
            {
                return refuseKernel(body, call, "an f32 literal or captured scalar for the sampleOr fallback")
            }

            outside = builder.constant(.F32, bits)
        }
        else if coefficient(body, args[3], ref literal)
        {
            outside = builder.constant(.I32, literal.bits)
        }
        else
        {
            return refuseKernel(body, call, "a u32 literal or captured scalar for the sampleOr fallback")
        }
    }
    else if args.count != 2 or method == null or method.value != id or name == "sampleOr"
    {
        let expected = name == "wrappedIndex" or name == "mirroredIndex" ? name : "clampedIndex"
        return refuseKernel(body, call, Format.toString("the GridIndex2.% method on the loop cell", expected))
    }

    let border = name == "wrappedIndex" ? GridBorder.Wrap : name == "mirroredIndex" ? GridBorder.Mirror : GridBorder.Clamp
    var insideX, insideY = NoValue
    let x      = neighborAxis(body, builder, args[sample ? 1 : 0], inputs.x, inputs.width, border, ref insideX)
    let y      = neighborAxis(body, builder, args[sample ? 2 : 1], inputs.y, inputs.height, border, ref insideY)
    if x == NoValue or y == NoValue
    {
        return refuseKernel(body, call, Format.toString("literal % offsets of -1, 0 or 1", name))
    }

    let local  = builder.compute(.Add, .I32, builder.compute(.Mul, .I32, y, inputs.width), x)
    let offset = builder.compute(.Mul, .I64, builder.compute(.ExtendU, .I64, local), builder.constant(.I64, 4))

    // Grid2 stores the read descriptors after target, width and height in
    // capture order. The resource index must match the selected descriptor.
    let address = elementAddress(builder, inputs.push, offset, second ? 2 : 1, second ? 16 : 12)
    if second
    {
        inputs.otherUsed = true
    }
    else
    {
        inputs.used = true
    }

    // A select evaluates both operands. Load from the already clamped position
    // and only then substitute the fallback for an out-of-bounds offset.
    let type = inputs.floating ? IrType.F32 : IrType.I32
    var value = builder.load(type, address)
    if sample and insideX != NoValue
    {
        value = builder.compute(.Select, type, value, outside, insideX)
    }

    if sample and insideY != NoValue
    {
        value = builder.compute(.Select, type, value, outside, insideY)
    }

    return {value, Swag.U32.Max}
}

private func pointwiseHelper(info: *const FunctionInfo)->bool
{
    return info.kind == .Normal and not info.isMethod and
           not info.isLambda and not info.isClosure and not info.isFallible and not info.isInferred and
           info.generic == 0 and info.bindings == 0 and not info.hasConstraints and
           info.paramCount != 0 and info.paramCount <= 2 and
           info.attributes.flags & (.Macro | .Mixin | .Compiler | .NoReturn) == .Zero
}

// Bind only calls resolved by normal overload selection in the partition or a scalar helper.
// A function value (including a shadowing local), method or macro cannot qualify
// by sharing a declaration's spelling. No speculative candidate is recorded.
func noteParallelHelper(body: *Body, site: *const CallSite, index: u32)
{
    let program = body.program
    let info    = program.function(index)
    if info.unit != body.unit or not pointwiseHelper(info) or info.paramCount != site.arguments.count or
       site.target.isValue() or site.hasReceiver or site.isCommuted or site.calleeNode == 0
    {
        return
    }

    let caller = program.function(body.function)
    if not isPartition(body) and (caller.returnType != info.returnType or not pointwiseHelper(caller))
    {
        return
    }

    let tree = body.tree()
    if tree.kindOf(site.calleeNode) != .Identifier or tree.kindOf(site.node) != .CallExpr or
       tree.kindOf(info.node) != .FunctionDecl or not named(body, site.calleeNode, program.symbols[info.symbol].name)
    {
        return
    }

    for ref param, i in program.paramsOf(index)
    {
        if param.type != info.returnType or param.name == 0 or param.isVariadic or param.init != 0 or
           param.isMove or param.isForward or site.arguments[i].name != 0
        {
            return
        }
    }

    let key = factKey(body.function, site.node)
    if not program.parallelHelpers.contains(key)
    {
        program.parallelHelpers.add(key, index)
    }
}

// Evaluate arguments once in the caller, even if a parameter is used multiple
// times. Only the resulting scalar values are visible in the callee. Reusing the
// scalar proof preserves overflow checks and keeps each callee isolated from caller locals.
private func kernelHelper(body: *Body, builder: *FunctionBuilder, node: NodeId, inputs: *KernelInputs, depth: u32)->KernelValue
{
    let program = body.program
    let found   = program.parallelHelpers.tryFind(factKey(inputs.owner, node))
    let scalar  = inputs.floating ? Native.F32 : Native.U32
    if found == null or program.function(found.value).unit != body.unit or
       program.function(found.value).returnType != scalar or
       body.tree().childList(node, Slot.CallExpr.Arguments).count != program.function(found.value).paramCount
    {
        return refuseKernel(body, node, inputs.floating
                            ? "a named helper in the same file with one or two positional f32 arguments and an f32 result"
                            : "a named helper in the same file with one or two positional u32 arguments and a u32 result")
    }

    let index = found.value
    for i in inputs.level where inputs.active[i] == index
    {
        return refuseKernel(body, node, "a helper call chain without recursion")
    }

    if inputs.level == inputs.active.count
    {
        return refuseKernel(body, node, "at most 4 active helpers on a call path")
    }

    if inputs.calls >= 16
    {
        return refuseKernel(body, node, "at most 16 helper calls per kernel")
    }
    inputs.calls += 1

    // A later declaration may only have a signature. Use normal body
    // checking to get the selected overloads of its calls, never a name lookup.
    if program.function(index).bodyState == .Waiting
    {
        lowerFunction(program, index)
    }

    let info = deref program.function(index)
    if info.bodyState != .Done
    {
        return refuseKernel(body, node, "a fully checked scalar helper body")
    }

    let tree = body.tree()
    var bindings: [..] const NodeId = []
    var expression = bodyOf(program, info)
    if expression != 0 and tree.kindOf(expression) == .EmbeddedBlock
    {
        let list = tree.childList(expression, Slot.EmbeddedBlock.Children)
        if list.count > 9
        {
            return refuseKernel(body, node, "at most 8 helper bindings before the return")
        }

        expression = 0
        if list.count != 0 and tree.kindOf(list[list.count - 1]) == .ReturnStmt
        {
            bindings   = list[until list.count - 1]
            expression = tree.child(list[list.count - 1], Slot.ReturnStmt.Value)
        }
    }

    if expression == 0
    {
        return refuseKernel(body, node, "a helper with a single return expression")
    }

    var local = KernelInputs{owner: index, floating: inputs.floating, strict: info.attributes.flags & .StrictFloat != .Zero}
    for argument, i in tree.childList(node, Slot.CallExpr.Arguments)
    {
        var value = kernelValue(body, builder, argument, inputs, depth + 1)
        if value.value == NoValue
        {
            return {}
        }
        // Parameters are typed values, never literal-only operators.
        value.literal = false
        local.locals.add(program.paramsOf(index)[i].name, value)
    }

    // Evaluate arguments before making the callee active, so f(f(x)) is
    // legal. Descendants and siblings share the kernel's 16-call budget.
    local.active = inputs.active
    local.active[inputs.level] = index
    local.level  = inputs.level + 1
    local.calls  = inputs.calls
    defer inputs.calls = local.calls

    // Only parameters and earlier declarations in this block are visible.
    // Share the node budget across all initializers and the return expression.
    for binding in bindings
    {
        if not kernelBinding(body, builder, binding, ref local, 0)
        {
            return {}
        }
    }

    var result = kernelValue(body, builder, expression, ref local, depth + 1)
    result.literal = false
    return result
}

private func kernelValue(body: *Body, builder: *FunctionBuilder, node: NodeId, inputs: *KernelInputs, depth: u32)->KernelValue
{
    let tree = body.tree()
    if depth >= 64
    {
        return refuseKernel(body, node, "an expression with at most 64 levels")
    }

    if inputs.level != 0
    {
        inputs.nodes += 1
        if inputs.nodes > 32
        {
            return refuseKernel(body, node, "at most 32 expression nodes per helper")
        }
    }

    var literal: Operand
    if inputs.floating and inputs.lanes == 1
    {
        var bits: u32
        if floatLiteralBits(body, node, ref bits)
        {
            return {builder.constant(.F32, bits), 0, true}
        }

        if tree.kindOf(node) == .SuffixLiteral
        {
            return refuseKernel(body, node, "an f32 literal")
        }
    }
    else if inputs.signedWord
    {
        var bits: u32
        if signedLiteralBits(body, node, ref bits)
        {
            return {builder.constant(.I32, bits), bits, true}
        }

        let kind = tree.kindOf(node)
        if kind == .SuffixLiteral or kind == .IntegerLiteral or kind == .HexaLiteral or kind == .BinaryLiteral or kind == .UnaryExpr
        {
            return refuseKernel(body, node, "an integer literal in the s32 range with no suffix or an '_s32' suffix")
        }
    }
    else if inputs.lanes == 1 and coefficient(body, node, ref literal)
    {
        return {builder.constant(.I32, literal.bits), literal.bits, true}
    }

    if tree.kindOf(node) == .ParenExpr
    {
        return kernelValue(body, builder, tree.child(node, Slot.ParenExpr.Value), inputs, depth + 1)
    }

    if inputs.lanes == 1 and
       not inputs.floating and not inputs.signedWord and
       tree.kindOf(node) == .CastExpr and
       tree.node(node).modifiers == 0
    {
        let type = tree.child(node, Slot.CastExpr.Type)
        if tree.kindOf(type) == .BuiltinType and
           body.operatorOf(type) == .TypeU32 and
           flatIndex(body, tree.child(node, Slot.CastExpr.Value), inputs.index, inputs.y != NoValue)
        {
            return {inputs.id, inputs.last}
        }
    }

    if not inputs.floating and inputs.y != NoValue and tree.kindOf(node) == .MemberAccessExpr
    {
        // All coordinates are below the cell count of a non-empty grid.
        if gridField(body, node, inputs.index, "x")
        {
            return {inputs.x, inputs.last}
        }

        if gridField(body, node, inputs.index, "y")
        {
            return {inputs.y, inputs.last}
        }

        if inputs.z != NoValue and gridField(body, node, inputs.index, "z")
        {
            return {inputs.z, inputs.last}
        }
    }

    if tree.kindOf(node) == .Identifier
    {
        if let local = inputs.locals.tryFind(body.nameOf(node))
        {
            return local.value
        }

        if inputs.level != 0
        {
            return refuseKernel(body, node, inputs.floating ? "a helper that reads only its f32 parameters and earlier bindings"
                                : "a helper that reads only its u32 parameters and earlier bindings")
        }
    }

    if inputs.scalar != 0 and named(body, node, inputs.scalar)
    {
        // A run-time capture has no compile-time bound tighter than the full u32 range.
        return {inputs.parameter, Swag.U32.Max}
    }

    if inputs.source != 0 and
       inputs.y != NoValue and
       inputs.z == NoValue and
       tree.kindOf(node) == .CallExpr and
       gridField(body, tree.child(node, Slot.CallExpr.Callee), inputs.index, "sampleOr")
    {
        return neighborValue(body, builder, node, inputs, sample: true)
    }

    if not inputs.signedWord and inputs.lanes == 1 and tree.kindOf(node) == .CallExpr and
       tree.kindOf(tree.child(node, Slot.CallExpr.Callee)) == .Identifier
    {
        return kernelHelper(body, builder, node, inputs, depth)
    }

    if tree.kindOf(node) == .IndexExpr and inputs.source != 0
    {
        let array  = tree.child(node, Slot.IndexExpr.Value)
        let index  = tree.child(node, Slot.IndexExpr.Index)
        let second = inputs.second != 0 and named(body, array, inputs.second)
        let input  = second or named(body, array, inputs.source)
        if input and inputs.y != NoValue and inputs.z == NoValue and tree.kindOf(index) == .CallExpr
        {
            return neighborValue(body, builder, index, inputs, right: second)
        }

        if not input or not flatIndex(body, index, inputs.index, inputs.y != NoValue)
        {
            return refuseKernel(body, node, inputs.y != NoValue ? "an access to the captured input at cell.index" : "an access to the captured input at the loop index")
        }

        if second
        {
            inputs.otherUsed = true
            return {inputs.otherValue, Swag.U32.Max}
        }

        inputs.used = true
        return {inputs.value, Swag.U32.Max}
    }

    let modifiers = tree.node(node).modifiers
    // Signed and unsigned words have the same low bits for these operations.
    // Never use the unsigned range proof to remove a signed overflow check.
    if inputs.signedWord
    {
        let operator = tree.kindOf(node) == .BinaryExpr ? body.operatorOf(node) : TokenKind.Invalid
        let bits = operator == .SymAmpersand or operator == .SymPipe or operator == .SymCircumflex
        let math = operator == .SymPlus or operator == .SymMinus or operator == .SymAsterisk
        if math and modifiers != NodeModifier.Wrap
        {
            return refuseKernel(body, node, "an explicit '#wrap' on each s32 arithmetic operator")
        }
        if not math and (not bits or modifiers != 0)
        {
            return refuseKernel(body, node, "s32 input elements, literals or a captured value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'")
        }
    }

    if inputs.lanes > 1 and
       not inputs.floating and
       (tree.kindOf(node) != .BinaryExpr or
        modifiers != 0 or
        (body.operatorOf(node) != .SymAmpersand and
         body.operatorOf(node) != .SymPipe and
         body.operatorOf(node) != .SymCircumflex))
    {
        return refuseKernel(body, node, Format.toString("'#simd [%] u32' input elements, a captured mask and bitwise '&', '|' or '^'", inputs.lanes))
    }

    var floatOp: IrOp
    if inputs.floating
    {
        let operator = tree.kindOf(node) == .BinaryExpr and modifiers == 0 ? body.operatorOf(node) : TokenKind.Invalid
        switch operator
        {
        case .SymPlus:     floatOp = .AddF
        case .SymMinus:    floatOp = .SubF
        case .SymAsterisk: floatOp = .MulF
        default:
            return refuseKernel(body,
                                node,
                                inputs.lanes > 1 ? Format.toString("'#simd [%] f32' input elements, a captured vector, addition, subtraction or multiplication", inputs.lanes)
                                : "f32 input elements, scalar values, addition, subtraction or multiplication")
        }

        // A strict caller does not constrain an independently compiled callee.
        // Copies need no annotation. Arithmetic must have the same contract on
        // the host as the generated kernel, which always uses NoContraction.
        if inputs.level != 0 and not inputs.strict
        {
            return refuseKernel(body, node, "'#[Swag.StrictFloat]' on a helper that performs f32 arithmetic")
        }
    }

    if tree.kindOf(node) != .BinaryExpr or (modifiers != 0 and modifiers != NodeModifier.Wrap)
    {
        return refuseKernel(body, node, "a u32 literal, the loop index cast to u32 or a supported arithmetic expression")
    }

    let a = kernelValue(body, builder, tree.child(node, Slot.BinaryExpr.Left), inputs, depth + 1)
    if a.value == NoValue
    {
        return {}
    }

    let b = kernelValue(body, builder, tree.child(node, Slot.BinaryExpr.Right), inputs, depth + 1)
    if b.value == NoValue
    {
        return {}
    }

    if a.literal and b.literal
    {
        return refuseKernel(body, node, "a single literal for a constant subexpression")
    }

    if inputs.lanes > 1 and not inputs.floating
    {
        let op = body.operatorOf(node) == .SymAmpersand ? IrOp.And : body.operatorOf(node) == .SymPipe ? IrOp.Or : IrOp.Xor
        return {emitDeviceLanes(builder, op, vectorTypeOf(.I32, inputs.lanes), a.value, b.value), Swag.U32.Max}
    }

    if inputs.floating
    {
        if inputs.lanes > 1
        {
            return {emitDeviceLanes(builder, floatOp, vectorTypeOf(.F32, inputs.lanes), a.value, b.value)}
        }

        return {builder.compute(floatOp, .F32, a.value, b.value, imm: RoundedFloat)}
    }

    // The host checked the operations and the runtime checks that the absolute index
    // fits in the array. Only remove overflow checks proved redundant over that whole array.
    const Max = cast(u64, Swag.U32.Max)
    var limit = Max
    var op: IrOp
    switch body.operatorOf(node)
    {
    case .SymPlus:
        op    = .Add
        limit = a.limit + b.limit

    case .SymAsterisk:
        op    = .Mul
        limit = a.limit * b.limit

    case .SymMinus:
        op = .Sub
        if not (a.literal and a.limit >= b.limit) and not (b.literal and b.limit == 0)
        {
            limit = Max + 1
        }

    case .SymSlash, .SymPercent:
        if not b.literal or b.limit == 0
        {
            return refuseKernel(body, node, "a positive literal divisor")
        }

        op    = body.operatorOf(node) == .SymSlash ? .DivU : .RemU
        limit = op == .DivU ? a.limit / b.limit : b.limit - 1

    case .SymAmpersand:
        op    = .And
        limit = Math.min(a.limit, b.limit)

    case .SymPipe:
        op = .Or

    case .SymCircumflex:
        op = .Xor

    case .SymGreaterGreater:
        if not b.literal or b.limit >= 32
        {
            return refuseKernel(body, node, "a literal shift count below 32")
        }

        op    = .ShrU
        limit = a.limit >> b.limit

    default:
        return refuseKernel(body, node, "a supported u32 arithmetic or bitwise operator")
    }

    if limit > Max and modifiers != NodeModifier.Wrap
    {
        return refuseKernel(body, node, "arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator")
    }

    return {builder.compute(op, .I32, a.value, b.value), Math.min(limit, Max)}
}

private func refuseKernel(body: *Body, node: NodeId, what: string)->KernelValue
{
    discard body.reject(.SemaErrParallelGpu, node, {"what", what})
    return {}
}
