#global #[Swag.StrictSafety]
#global internal

using Core

// Tells how an operand reaches the operation under test.
enum IrOperandForm: u8
{
    Register     // As a parameter
    Constant     // As a constant of the function
}

// Runs one binary operation in an interpreter, or returns what stopped it.
func evaluateBinary(op: IrOp, type: IrType, a, b: u64, form: IrOperandForm = .Register)->InterpreterResult
{
    let resultType = traitsOf(op) & .Compares ? IrType.I8 : type
    var module: IrModule
    var builder    = IrWriter.start(ref module, "binary", resultType, [type, type])
    let right      = form == .Constant ? builder.op(.Const, type, imm: b) : 1_u32
    builder.ret(builder.op(op, type, 0, right))
    return runOnce(ref module, 0, [a, b])
}

// Branches on a comparison, which the interpreter runs as one instruction, and returns its outcome.
func evaluateBranch(op: IrOp, type: IrType, a, b: u64, form: IrOperandForm, fallsWhenTrue: bool)->u64
{
    var module: IrModule
    var builder = IrWriter.start(ref module, "branch", .I64, [type, type])
    let first   = builder.addBlock()
    let second  = builder.addBlock()
    let right   = form == .Constant ? builder.op(.Const, type, imm: b) : 1_u32
    let result  = builder.op(op, type, 0, right)
    builder.branch(result, fallsWhenTrue ? first : second, fallsWhenTrue ? second : first)
    builder.begin(first)
    builder.ret(builder.integer(.I64, fallsWhenTrue ? 1 : 0))
    builder.begin(second)
    builder.ret(builder.integer(.I64, fallsWhenTrue ? 0 : 1))
    return runOnce(ref module, 0, [a, b]).value
}

// Runs one operation with one operand of type `from`.
func evaluateUnary(op: IrOp, from, target: IrType, a: u64)->InterpreterResult
{
    var module: IrModule
    var builder = IrWriter.start(ref module, "unary", target, [from])
    builder.ret(builder.op(op, target, 0))
    return runOnce(ref module, 0, [a])
}

// Loads `module` in a new interpreter and calls function `index`.
func runOnce(module: *const IrModule, index: u32, arguments: [..] const u64)->InterpreterResult
{
    var interpreter: Interpreter
    requireLoaded(ref interpreter, module)
    return interpreter.call(index, arguments)
}

// Returns what a function gives in a new interpreter that can reach `cells`, whose address is among the arguments.
func runOver(module: *const IrModule, index: u32, cells: [..] u64, arguments: [..] const u64)->u64
{
    var interpreter: Interpreter
    requireLoaded(ref interpreter, module)
    interpreter.allowMemory(ref cells[0], cells.count * #sizeof(u64))
    let result = interpreter.call(index, arguments)
    Swag.require(result.isFinished())
    return result.value
}

func requireLoaded(interpreter: *Interpreter, module: *const IrModule, options: InterpreterOptions = {})
{
    let check = interpreter.load(module, options)
    if not check.isValid()
    {
        Console.println(check.message)
        Swag.require(false)
    }
}
