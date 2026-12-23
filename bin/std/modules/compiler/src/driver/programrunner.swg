#global internal
#global namespace Driver

using Core

// Receives what a program running in the driver prints.
//
// Its address is the context of the program, so it must not move while the program can run.
struct Printed
{
    text:  String     // Not written yet
    write: maybe Output = null     // Where the text goes, a line at a time, or null to keep it in `text`
}

impl Printed
{
    mtd append(value: string)
    {
        .text.append(value)
        if .write and Slice.contains(cast([..] const u8, value), '\n'_u8)
        {
            .flush()
        }
    }

    // Writes a float that is too large for its whole part to be an integer.
    mtd appendScientific(value: f64)
    {
        var mantissa = Math.abs(value)
        var exponent = 0_u64
        while mantissa >= 10
        {
            mantissa /= 10
            exponent += 1
        }

        .text.append(value < 0 ? "-" : "")
        for i in 17
        {
            let digit = cast(u8, mantissa)
            .text.append(cast(u8, '0' + digit))
            .text.append(i ? "" : ".")
            mantissa = (mantissa - cast(f64, digit)) * 10
        }

        .text.appendFormat("e+%", exponent)
    }

    // Writes what is left.
    mtd flush()
    {
        if .write and not .text.isEmpty()
        {
            .write(.text)
            .text.clear()
        }
    }
}

// Tells why a function of a program did not return.
struct ProgramStop
{
    message:  String            // Nothing when it returned
    position: u32 = NoValue     // Position of the program, as in `IrInst.position`, or `NoValue`
}

// Runs the functions of a program in the process of the driver.
//
// The global variables keep their values from one call to the next.
#[Swag.NoCopy]
struct ProgramRunner
{
    private
    {
        isCompiled:  bool
        interpreter: Interpreter
        compiled:    JitProgram
    }
}

impl ProgramRunner
{
    // Loads a module, whose host functions it chooses, and returns why it cannot.
    mtd load(module: *IrModule, engine: Engine)->String
    {
        for ref host in module.hosts
        {
            host.address = hostFunction(host.name)
            if host.address == null
            {
                return Format.toString("the function '%' has no body and the driver does not provide it", host.name)
            }
        }

        let check = verifyModule(module)
        if not check.isValid()
        {
            return Format.toString("internal compiler error: the code is not valid: %", check.message)
        }

        .isCompiled = engine == .Jit
        if .isCompiled
        {
            var compiled = catch JitProgram.compile(module)
            {
                return "the system does not give the memory of the program"
            }

            .compiled = #move compiled
        }
        else if not .interpreter.load(module).isValid()
        {
            return "internal compiler error: the interpreter refuses the code"
        }

        return {}
    }

    // Calls a function without parameter and without result.
    mtd call(function: u32)->ProgramStop
    {
        if .isCompiled
        {
            let entry = cast(func(), .compiled.address(function))
            entry()
            let trap = .compiled.trap()
            switch trap.reason
            {
            case .None: return {}
            case .StackOverflow: return {"the program uses too much stack"}
            case .Trap: return {trapText(trap.code), trap.position}
            case .Host: return {"the driver stopped the program"}
            }
        }

        let result = .interpreter.call(function, [])
        switch result.status
        {
        case .Finished:      return {}
        case .Trapped:       return {trapText(result.trap), result.position}
        case .StackOverflow: return {"the program uses too much stack", result.position}
        case .BadAddress:    return {"the program uses memory that it does not own", result.position}
        case .OutOfBudget:   return {"the program does not end", result.position}
        default:             return {Format.toString("the interpreter stopped: %", result.status), result.position}
        }
    }
}

// Returns what a stop of a program means, in the words of its runtime.
func trapText(trap: IrTrap)->string
{
    switch trap
    {
    case .Unreachable:  return "code marked as unreachable was reached"
    case .Assert:       return "assertion does not hold"
    case .Bounds:       return "index is outside the collection"
    case .DivideByZero: return "division by zero"
    case .Overflow:     return "integer overflow"
    case .NullAddress:  return "value is null"
    case .InvalidCast:  return "dynamic cast does not match the concrete type"
    case .Domain:       return "argument is outside the accepted domain"
    }
}

// Returns the function that stands for one of [[Compiler.RuntimeCall]] in the driver.
private func hostFunction(name: string)->maybe *const void
{
    switch name
    {
    case "Swag.PrintText":   return cast(*const void, ref printText)
    case "Swag.PrintSigned": return cast(*const void, ref printSigned)
    case "Swag.PrintUnsigned", "Swag.PrintAddress": return cast(*const void, ref printUnsigned)
    case "Swag.PrintFloat":  return cast(*const void, ref printFloat)
    case "Swag.PrintBool":   return cast(*const void, ref printBool)
    case "Swag.Floor":       return cast(*const void, ref floor)
    case "Swag.Ceil":        return cast(*const void, ref ceil)
    case "Swag.Round":       return cast(*const void, ref round)
    case "Swag.Trunc":       return cast(*const void, ref trunc)
    default: return null
    }
}

#[Swag.CallingConvention(.C)]
{
    private func printText(printed: *Printed, text: [*] const u8, count: u64, _: u8)
    {
        printed.append(Swag.makeString(text, count))
    }

    private func printSigned(printed: *Printed, value: s64) { printed.text.appendFormat("%", value) }
    private func printUnsigned(printed: *Printed, value: u64) { printed.text.appendFormat("%", value) }
    private func printBool(printed: *Printed, value: bool) { printed.text.append(value ? "true" : "false") }

    // Writes a float as `Swag.print` does: a single zero after a whole number, or eight decimals.
    private func printFloat(printed: *Printed, value: f64)
    {
        if not Math.isFinite(value)
        {
            printed.text.append(value != value ? "nan" : value < 0 ? "-inf" : "inf")
            return
        }

        let size = Math.abs(value)
        if size >= 9.2e18
        {
            printed.appendScientific(value)
            return
        }

        var integer = cast(u64, size)
        var decimal = cast(u64, (size - cast(f64, integer)) * 1e8 + 0.5)
        if decimal >= 100_000_000
        {
            integer += 1
            decimal = 0
        }

        printed.text.append(value < 0 ? "-" : "")
        printed.text.appendFormat("%.", integer)
        var place = 10_000_000_u64
        while decimal != 0 and decimal < place
        {
            printed.text.append("0")
            place /= 10
        }

        printed.text.appendFormat("%", decimal)
    }

    private func floor(x: f64)->f64 => Swag.floor(x)
    private func ceil(x: f64)->f64  => Swag.ceil(x)
    private func round(x: f64)->f64 => Swag.round(x)
    private func trunc(x: f64)->f64 => Swag.trunc(x)
}
