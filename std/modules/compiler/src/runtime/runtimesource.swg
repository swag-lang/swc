#global internal
#global namespace Runtime

// The functions of the Linux system that [[NativeText]] and [[LinuxText]] need. The first one returns the number of
// bytes written, or an error below zero.
const LinuxSystemText = #raw """
namespace System
{
    func write(descriptor: s32, text: [*] const u8, count: u64)->s64;
    func exit(code: s32);
    func open(path: [*] const u8, flags, mode: s32)->s64;
    func read(descriptor: s32, buffer: u64, count: u64)->s64;
    func close(descriptor: s32)->s64;
    func map(address, size: u64, protection, flags, descriptor: s32, offset: u64)->s64;
    func unmap(address, size: u64)->s64;
    func action(signal: s32, new, old, size: u64)->s64;
    func protect(address, size: u64, protection: s32)->s64;
    func alternate(new, old: u64)->s64;
    func leave();
    func identity()->s32;
    func send(process, signal: s32)->s64;
    func pause()->s64;
}
"""

// What the system does for a program that has no host.
const LinuxText = #raw """
namespace Host
{
    // Private pages that can be read and written, without a file.
    func __ReserveMemory(_: u64, size: u64)->u64
    {
        let address = System.map(0, size, 3, 0x22, -1, 0)
        return address > 0 ? cast(u64, address) : 0
    }

    func __ReleaseMemory(_: u64, address, size: u64) { discard System.unmap(address, size) }

    // Reads the arguments from the system, as a library has them too.
    func __ReadArguments(_: u64, buffer, capacity: u64)->u64
    {
        const Path = "/proc/self/cmdline\0"

        let file = System.open(Path.buffer, 0, 0)
        if file < 0 { return 0 }
        var rest:  [512] u8
        var total: u64
        while true
        {
            let isKept = total < capacity
            let count  = System.read(cast(s32, file), isKept ? buffer + total : cast(u64, ref rest[0]), isKept ? capacity - total : 512)
            if count == -4 { continue }
            if count <= 0 { break }
            total += cast(u64, count)
        }

        discard System.close(cast(s32, file))
        return total
    }
}

namespace Fault
{
    // The stack that a handler runs on starts with this word, which tells the threads of the program from the ones of
    // other languages. `runtime/os.linux.exception.swg` gives the same to the other threads: a change there is a change here.
    const StackSize = 0x1_0000_u64
    const StackMark = 0x6B63_6174_5367_6177_u64

    const OnStack = 0x0800_0000_u64

    var isReporting: u32

    // Gives the first thread a stack for the handlers, after a page that nothing can use.
    func prepare()
    {
        const Page = 4096_u64

        let memory = System.map(0, StackSize + Page, 0, 0x22, -1, 0)
        if memory <= 0 { return; }
        let stack = cast(u64, memory) + Page
        if System.protect(stack, StackSize, 3) != 0 { return; }
        deref cast(*u64, stack) = StackMark
        var given: [3] u64 = [stack, 0, StackSize]
        var known: [3] u64
        discard System.alternate(cast(u64, ref given[0]), cast(u64, ref known[0]))

        // A library that starts before the program can have its own.
        if known[1] & 2 == 0 { discard System.alternate(cast(u64, ref known[0]), 0) }
    }

    // Returns the address of `System.leave`, which `nativeruntime.swg` writes here.
    func leaving()->u64 => 0

    // Tells why the program ends when it follows a wrong pointer or uses too much stack. What a library already
    // handles stays as it is.
    func watch()
    {
        prepare()
        for signal in [11, 7]
        {
            // The handler receives three arguments, runs on the other stack, and ends with `leave`.
            var given: [4] u64 = [cast(u64, ref tell), 0x0400_0004 | OnStack, leaving(), 0]
            var known: [4] u64
            discard System.action(signal, cast(u64, ref given[0]), cast(u64, ref known[0]), 8)
            if known[0] != 0 { discard System.action(signal, cast(u64, ref known[0]), 0, 8) }
        }
    }

    // Lets the handler of the tests run when no stack is left.
    func prepareTests()
    {
        prepare()
        for signal in [11, 7, 8]
        {
            var known: [4] u64
            if System.action(signal, 0, cast(u64, ref known[0]), 8) != 0 { continue; }
            known[1] |= OnStack
            discard System.action(signal, cast(u64, ref known[0]), 0, 8)
        }
    }

    // Gives the faults back to an ordinary program.
    func release()
    {
        var none: [4] u64
        for signal in [11, 7, 8] { discard System.action(signal, cast(u64, ref none[0]), 0, 8) }
        watch()
    }

    // Returns the place of the stack that the handler runs on, or zero for a thread that is not one of the program.
    func stackOf(context: u64)->u64
    {
        let stack = cast([*] const u64, context + 16)
        if stack[1] & 2 != 0 or stack[2] != StackSize { return 0 }
        return deref cast(*const u64, stack[0]) == StackMark ? stack[0] : 0
    }

    // Returns why the processor refused an instruction. The code of the program touches a new part of the stack in
    // order, so an address next to the stack pointer is one that the stack cannot reach.
    func reasonOf(signal: s32, info, context: u64)->u32
    {
        const Below = 256_u64
        const Above = 0x1_0000_u64

        if signal == 8 { return 3 }

        // The system gives no address for one that the processor cannot have.
        if cast([*] const s32, info)[2] == 0x80 { return 11 }
        let address = cast([*] const u64, info)[2]
        if address < 0x1_0000 { return 5 }
        let stack = cast([*] const u64, context + 40)[15]
        return address + Below >= stack and address < stack + Above ? Stop.TooMuchStack : 11
    }

    // Writes the reason, then lets the instruction run again, which ends the process as if nothing handled the signal.
    // Only the system can be called: the thread can have stopped anywhere.
    func tell(signal: s32, info, context: u64)
    {
        // Another thread writes, and ends the process.
        while Swag.atomicExchange(ref isReporting, 1) != 0 { discard System.pause() }

        let isSent = cast([*] const s32, info)[2] <= 0
        if not isSent and stackOf(context) != 0
        {
            Text.writeString(2, "error: ")
            Text.writeString(2, Stop.reason(reasonOf(signal, info, context)))
            Text.writeString(2, "\n")
        }

        var none: [4] u64
        discard System.action(signal, cast(u64, ref none[0]), 0, 8)
        if isSent { discard System.send(System.identity(), signal) }
    }

    // Sends the thread to the routine that stops the program, with the place of the instruction that the
    // processor refused. The kernel ends the signal first, so this stop is like any other.
    //
    // Each row holds an offset in the code, then the position from there on in its upper half. The code of the
    // program starts at `base` with this routine, and the last row is its end. The code before the first row reads and
    // writes bytes for a function, and leaves the stack as it is: the place is the one of its call.
    func handle(signal: s32, info, context, rows: u64, count: u32, base: u64)
    {
        let registers = cast([*] u64, context + 40)
        let known     = cast([*] const u64, rows)
        var place     = registers[16] - #wrap base
        var position  = 0xFFFF_FFFF_u64
        if place < known[0] & 0xFFFF_FFFF { place = deref cast(*const u64, registers[15]) - #wrap base - #wrap 1 }
        if count != 0 and place < known[count - 1] & 0xFFFF_FFFF
        {
            var low  = 0_u32
            var high = count
            while low < high
            {
                let middle = (low + high) / 2
                if known[middle] & 0xFFFF_FFFF <= place { low = middle + 1 }
                else { high = middle }
            }

            if low != 0 { position = known[low - 1] >> 32 }
        }

        // When no stack is left, what follows runs on the one of this handler.
        let reason = reasonOf(signal, info, context)
        let stack  = reason == Stop.TooMuchStack ? stackOf(context) : 0
        registers[8]  = reason
        registers[9]  = position
        registers[12] = 0
        registers[15] = (stack != 0 ? stack + StackSize : (registers[15] - 128) & ~15_u64) - 8
        registers[16] = base
    }
}
"""

// The functions of `kernel32.dll` that [[WindowsText]] needs.
const WindowsSystemText = #raw """
namespace Kernel
{
    func GetStdHandle(which: u32)->u64;
    func WriteFile(file: u64, text: [*] const u8, count: u32, written: *u32, overlapped: u64)->s32;
    func ExitProcess(code: u32);
    func GetCommandLineW()->[*] const u16;
    func VirtualAlloc(address, size: u64, kind, protection: u32)->u64;
    func VirtualFree(address, size: u64, kind: u32)->s32;
    func SetThreadStackGuarantee(size: *u32)->s32;
    func SetUnhandledExceptionFilter(filter: u64)->u64;
}
"""

// The same for Windows, under the names that [[LinuxSystemText]] gives where [[NativeText]] uses them.
const WindowsText = #raw """
namespace System
{
    func write(descriptor: s32, text: [*] const u8, count: u64)->s64
    {
        const Largest = 0x4000_0000_u64

        var written: u32
        let file = Kernel.GetStdHandle(descriptor == 1 ? 0xFFFF_FFF5_u32 : 0xFFFF_FFF4)
        let size = cast(u32, count < Largest ? count : Largest)
        return Kernel.WriteFile(file, text, size, ref written, 0) != 0 ? cast(s64, written) : -1
    }

    func exit(code: s32) { Kernel.ExitProcess(cast #bit (u32, code)) }
}

namespace Fault
{
    // What is kept of the stack of a thread for its last function. It also tells the threads of the program from the ones
    // of other languages. `runtime/os.win32.swg` gives the same to the other threads: a change there is a change here.
    const StackSize = 0x1_0000_u32

    // Tells why the program ends when it follows a wrong pointer or uses too much stack. What a library already
    // handles stays as it is.
    func watch()
    {
        var size  = StackSize
        discard Kernel.SetThreadStackGuarantee(ref size)
        let known = Kernel.SetUnhandledExceptionFilter(cast(u64, ref tell))
        if known != 0 { discard Kernel.SetUnhandledExceptionFilter(known) }
    }

    // Writes the reason, and lets the system end the process. `parts` holds the address of the exception, then the one
    // of the state of the thread.
    func tell(parts: [*] const u64)->s32
    {
        const AccessViolation = 0xC000_0005_u32
        const InPageError     = 0xC000_0006_u32
        const StackOverflow   = 0xC000_00FD_u32
        const AddressAt       = 5     // Second detail of the first two, in words

        // Zero asks for what is kept.
        var size = 0_u32
        discard Kernel.SetThreadStackGuarantee(ref size)
        if size < StackSize { return 0 }

        let record = cast([*] const u64, parts[0])
        let code   = cast(u32, record[0] & 0xFFFF_FFFF)
        if code != AccessViolation and code != InPageError and code != StackOverflow { return 0 }

        Text.writeString(2, "error: ")
        Text.writeString(2, Stop.reason(code == StackOverflow ? Stop.TooMuchStack : record[AddressAt] < 0x1_0000 ? 5 : 11))
        Text.writeString(2, "\n")
        return 0
    }
}

namespace Host
{
    // Pages that can be read and written.
    func __ReserveMemory(_: u64, size: u64)->u64 => Kernel.VirtualAlloc(0, size, 0x3000, 4)

    func __ReleaseMemory(_: u64, address, _: u64) { discard Kernel.VirtualFree(address, 0, 0x8000) }

    // The bytes of the arguments, of which only the first ones are kept.
    struct ArgumentText
    {
        buffer:   u64
        capacity: u64
        count:    u64
    }

    func addByte(text: *ArgumentText, value: u32)
    {
        if text.count < text.capacity { deref cast(*u8, text.buffer + text.count) = cast(u8, value) }
        text.count += 1
    }

    // Adds the character at `at` in UTF-8, and returns the place of the next one. Half a pair alone becomes the
    // character that stands for an error.
    func addCharacter(text: *ArgumentText, line: [*] const u16, at: u64)->u64
    {
        var value = cast(u32, line[at])
        var next  = at + 1
        if value >= 0xD800 and value < 0xE000
        {
            let low    = cast(u32, line[next])
            let isPair = value < 0xDC00 and low >= 0xDC00 and low < 0xE000
            value = isPair ? 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00) : 0xFFFD
            next  += isPair ? 1 : 0
        }

        if value < 0x80
        {
            addByte(text, value)
            return next
        }

        if value < 0x800 { addByte(text, 0xC0 | value >> 6) }
        else if value < 0x10000
        {
            addByte(text, 0xE0 | value >> 12)
            addByte(text, 0x80 | value >> 6 & 0x3F)
        }
        else
        {
            addByte(text, 0xF0 | value >> 18)
            addByte(text, 0x80 | value >> 12 & 0x3F)
            addByte(text, 0x80 | value >> 6 & 0x3F)
        }

        addByte(text, 0x80 | value & 0x3F)
        return next
    }

    // Splits the line of the process, by the rules of `runtime/commandline.swg`: a change there is a change
    // here.
    func __ReadArguments(_: u64, buffer, capacity: u64)->u64
    {
        const Space     = 32_u16
        const Tab       = 9_u16
        const Quote     = 34_u16
        const Backslash = 92_u16

        var text: ArgumentText
        text.buffer   = buffer
        text.capacity = capacity
        let line = Kernel.GetCommandLineW()

        // The name of the program has no escape.
        let isQuoted = line[0] == Quote
        var at = isQuoted ? 1_u64 : 0
        while line[at] != 0 and (isQuoted ? line[at] != Quote : line[at] != Space and line[at] != Tab)
        {
            at = addCharacter(ref text, line, at)
        }

        if isQuoted and line[at] != 0 { at += 1 }
        addByte(ref text, 0)
        while true
        {
            while line[at] == Space or line[at] == Tab { at += 1 }
            if line[at] == 0 { break }

            var isInside = false
            while line[at] != 0 and (isInside or line[at] != Space and line[at] != Tab)
            {
                var slashes = 0_u64
                while line[at] == Backslash
                {
                    slashes += 1
                    at      += 1
                }

                let isEscape = line[at] == Quote
                for isEscape ? slashes / 2 : slashes { addByte(ref text, Backslash) }
                if isEscape
                {
                    at += 1
                    if slashes % 2 != 0 { addByte(ref text, Quote) }
                    else if isInside and line[at] == Quote
                    {
                        addByte(ref text, Quote)
                        at       += 1
                        isInside = false
                    }
                    else { isInside = not isInside }
                }
                else if slashes == 0 { at = addCharacter(ref text, line, at) }
            }

            addByte(ref text, 0)
        }

        return text.count
    }
}
"""

// The functions of the program that has no host, in the subset that the semantic layer accepts.
//
// Those of `Host` have the names and the parameters of `RuntimeCall`. The text of the numbers is the
// one of `runtime/print.swg`: a change there is a change here.
const NativeText = #raw """
namespace Host
{
    func __StopWithPanic(_: u64, text, count, file, fileCount: u64, line, column, kind: u32)
    {
        describe(text, count, file, fileCount, line, column, kind)
        Tests.abandon()
        System.exit(Stop.ExitCode)
    }

    func __ReportCheck(_: u64, text, count, file, fileCount: u64, line, column: u32)->u64
    {
        if not Tests.isRunning { return 0 }
        describe(text, count, file, fileCount, line, column, 4)
        Swag.atomicStore(ref Tests.hasFailed, 1)
        return 1
    }

    // The test can have expected those that it reported.
    func __EndChecks(_: u64, isFailed: u64) { Swag.atomicStore(ref Tests.hasFailed, isFailed != 0 ? 1 : 0) }

    // Writes why the program fails. The kinds are those of `Semantic.MessageKind`.
    func describe(text, count, file, fileCount: u64, line, column, kind: u32)
    {
        if fileCount != 0
        {
            var buffer: [48] u8
            var at = Text.append(buffer, 0, ":")
            at = Text.append(buffer, Text.appendUnsigned(buffer, at, cast(u64, line)), ":")
            at = Text.append(buffer, Text.appendUnsigned(buffer, at, cast(u64, column)), ": ")
            Text.write(2, Swag.makeSlice(cast([*] const u8, file), fileCount), fileCount)
            Text.write(2, buffer, at)
        }

        Text.writeString(2, kind == 3 ? "error: assertion does not hold" : kind == 4 ? "error: check does not hold" : "error: panic")
        if count != 0 or kind == 0
        {
            Text.writeString(2, ": ")
            Text.write(2, Swag.makeSlice(cast([*] const u8, text), count), count)
        }

        Text.writeString(2, "\n")
    }

    func PrintText(_: u64, text: [*] const u8, count: u64, _: u8)
    {
        Text.write(1, Swag.makeSlice(text, count), count)
    }

    func PrintSigned(_: u64, value: s64)
    {
        var buffer: [32] u8
        let end = Text.appendSigned(buffer, 0, value)
        Text.write(1, buffer, end)
    }

    func PrintUnsigned(_: u64, value: u64)
    {
        var buffer: [32] u8
        let end = Text.appendUnsigned(buffer, 0, value)
        Text.write(1, buffer, end)
    }

    func PrintAddress(context: u64, value: u64) { PrintUnsigned(context, value) }

    func PrintBool(_: u64, value: bool)
    {
        Text.writeString(1, value ? "true" : "false")
    }

    func PrintFloat(_: u64, value: f64)
    {
        var buffer: [64] u8
        let end = Text.appendFloat(buffer, value)
        Text.write(1, buffer, end)
    }
}

namespace Text
{
    // Writes the first `count` bytes, or stops at the first error that does not come from a signal.
    func write(descriptor: s32, text: [..] const u8, count: u64)
    {
        const Interrupted = -4_s64

        var offset = 0_u64
        while offset < count
        {
            let written = System.write(descriptor, text.buffer + offset, count - offset)
            if written > 0 { offset += cast(u64, written) }
            else if written != Interrupted { break }
        }
    }

    func writeString(descriptor: s32, text: string)
    {
        if text.count != 0 { write(descriptor, Swag.makeSlice(text.buffer, text.count), text.count) }
    }

    // Each of these writes at `at`, and returns the place that follows.

    func append(buffer: [..] u8, at: u64, text: string)->u64
    {
        for i in text.count { buffer[at + i] = text[i] }
        return at + text.count
    }

    func appendUnsigned(buffer: [..] u8, at, value: u64)->u64
    {
        var count = 1_u64
        var rest  = value / 10
        while rest != 0
        {
            rest  /= 10
            count += 1
        }

        rest = value
        var place = at + count
        while place > at
        {
            place         -= 1
            buffer[place] = cast(u8, 48 + rest % 10)
            rest          /= 10
        }

        return at + count
    }

    func appendSigned(buffer: [..] u8, at: u64, value: s64)->u64
    {
        if value >= 0 { return appendUnsigned(buffer, at, cast(u64, value)) }
        buffer[at] = 45
        return appendUnsigned(buffer, at + 1, 0_u64 - #wrap cast #bit (u64, value))
    }

    // Writes a finite value whose whole part does not fit in 64 bits.
    func appendScientific(buffer: [..] u8, value: f64)->u64
    {
        var mantissa = value < 0 ? -value : value
        var exponent = 0_u64
        while mantissa >= 10
        {
            mantissa /= 10
            exponent += 1
        }

        var at = 0_u64
        if value < 0 { at = append(buffer, 0, "-") }
        for i in 17
        {
            let digit = cast(u8, mantissa)
            buffer[at] = 48 + digit
            at         += 1
            mantissa   = (mantissa - cast(f64, digit)) * 10
            if i == 0 { at = append(buffer, at, ".") }
        }

        return appendUnsigned(buffer, append(buffer, at, "e+"), exponent)
    }

    func appendFloat(buffer: [..] u8, value: f64)->u64
    {
        const Scale = 100_000_000_s64

        if value != value { return append(buffer, 0, "nan") }
        if value > Swag.F64.Max { return append(buffer, 0, "inf") }
        if value < -Swag.F64.Max { return append(buffer, 0, "-inf") }
        if value >= 9223372036854775808.0 or value < -9223372036854775808.0 { return appendScientific(buffer, value) }

        var whole    = cast(s64, value)
        var fraction = value - cast(f64, whole)
        if fraction < 0 { fraction = -fraction }
        for 8 { fraction *= 10 }

        var decimals = cast(s64, fraction)
        if fraction - cast(f64, decimals) > 0.5 { decimals += 1 }
        if decimals == Scale
        {
            whole    += value < 0 ? -1_s64 : 1_s64
            decimals = 0
        }

        // A whole part of zero has no sign of its own.
        var at = 0_u64
        if whole == 0 and value < 0 { at = append(buffer, 0, "-") }
        at = append(buffer, appendSigned(buffer, at, whole), ".")
        if decimals != 0
        {
            var place = Scale / 10
            while decimals < place
            {
                at    = append(buffer, at, "0")
                place /= 10
            }
        }

        return appendSigned(buffer, at, decimals)
    }
}

namespace Stop
{
    // The exit code of a program after a panic.
    const ExitCode = 102_s32

    // A reason that no check gives: the system refused more stack.
    const TooMuchStack = 14_u32

    // A source of the program, as `nativeruntime.swg` writes it. The places count from the start of the table.
    struct Source
    {
        first:     u32     // Position of its first byte in the program
        path:      u32     // Place of its path
        pathCount: u32
        lines:     u32     // Place of the lines: what each one adds to the index and to the offset of the previous one
        lineCount: u32
    }

    func reason(trap: u32)->string
    {
        switch trap
        {
        case 0:  return "code marked as unreachable was reached"
        case 1:  return "assertion does not hold"
        case 2:  return "index is outside the collection"
        case 3:  return "division by zero"
        case 4:  return "integer overflow"
        case 5:  return "value is null"
        case 6:  return "dynamic cast does not match the concrete type"
        case 7:  return "argument is outside the accepted domain"
        case 8:  return "cannot access the payload because a different tagged-union case is active"
        case 9:  return "a breakpoint was reached without a debugger"
        case 10: return "uncaught runtime error"
        case 11: return "memory access violation"
        case 12: return "shift amount is negative or not below the bit width of the shifted value"
        case 13: return "loop count is negative"
        case 14: return "the program uses too much stack"
        default: return "runtime error"
        }
    }

    // What precedes the sources.
    struct Sources
    {
        count: u32
        end:   u32     // Position after the last source
    }

    // Reads a number of the lines, by groups of 7 bits, and returns where the next one starts.
    func readNumber(from: [*] const u8, number: *u32)->[*] const u8
    {
        var at    = from
        var shift = 0_u32
        while true
        {
            let byte = at[0]
            deref number |= (cast(u32, byte) & 127) << shift
            shift += 7
            at    += 1
            if byte < 128 { return at }
        }
    }

    // Reports why the program stops, on the error output, and ends the process. A position without a
    // bit at zero is not in a source.
    func report(sources: *const Sources, trap, position: u32)
    {
        if position < sources.end
        {
            let bytes   = cast([*] const u8, sources)
            let records = cast([*] const Source, bytes + #sizeof(Sources))
            var index   = 0_u32
            while index + 1 < sources.count and position >= records[index + 1].first { index += 1 }

            let source = ref records[index]
            let offset = position - source.first
            var from   = bytes + source.lines
            var line   = 0_u32
            var start  = 0_u32
            for source.lineCount
            {
                var number   = 0_u32
                var distance = 0_u32
                from = readNumber(from, ref number)
                from = readNumber(from, ref distance)
                if start + distance > offset { break }
                line  += number
                start += distance
            }

            var buffer: [48] u8
            var at = Text.append(buffer, 0, ":")
            at = Text.append(buffer, Text.appendUnsigned(buffer, at, cast(u64, line + 1)), ":")
            at = Text.append(buffer, Text.appendUnsigned(buffer, at, cast(u64, offset - start + 1)), ": ")
            let count = cast(u64, source.pathCount)
            Text.write(2, Swag.makeSlice(bytes + source.path, count), count)
            Text.write(2, buffer, at)
        }

        Text.writeString(2, "error: ")
        Text.writeString(2, reason(trap))
        Text.writeString(2, "\n")
        Tests.abandon()
        System.exit(ExitCode)
    }
}

// What a file of tests says of them, in the lines of `runtime/tests.swg`: a change there is a change here.
namespace Tests
{
    var executed:  u32
    var failed:    u32
    var hasFailed: u32     // A check of the test that runs did not hold
    var isRunning: bool
    var name:      string = ""
    var arguments: u64     // Those of the process when they choose tests, each one followed by a zero
    var last:      u64     // Where they end
    var isListing: bool    // The tests are named, and do not run

    // Reads which tests the arguments ask for, among those of a list, which holds the path, the tag and the name of
    // each one. `swag.test-file=` gives a part of the path, `swag.test-tag=` a tag to run, or to leave out after `!`,
    // and `swag.test-list` asks to name them instead of running them. The driver does the same for a program that
    // runs in memory, in `testchoice.swg`: a change there is a change here.
    func choose(list: [*] const u8, size: u64)
    {
        let count = Host.__ReadArguments(0, 0, 0)
        if count == 0 { return; }
        let memory = Host.__ReserveMemory(0, count)
        if memory == 0 { return; }
        discard Host.__ReadArguments(0, memory, count)
        var at = memory
        while at < memory + count
        {
            let argument = textAt(at)
            isListing    = isListing or argument == "swag.test-list"
            let file     = fileOf(argument)
            if file.count != 0 and not hasFile(list, size, file) { refuse(argument) }
            at += argument.count + 1
        }

        arguments = memory
        last      = memory + count
        var place = 0_u64
        var isAny = size == 0
        while place < size
        {
            let path = textAt(cast(u64, list + place))
            if isAsked(path, textAt(cast(u64, list + place) + path.count + 1))
            {
                isAny = true
                if isListing
                {
                    Text.writeString(1, "[swag.test] path=")
                    Text.writeString(1, path)
                    Text.writeString(1, "\n")
                }
            }

            place = afterTest(list, place)
        }

        if not isAny { refuse("the tags of the arguments") }
    }

    // Returns whether to run a test, whose path comes first and whose tag follows.
    func isChosen(texts: [*] const u8, _: u64)->bool
    {
        let path = textAt(cast(u64, texts))
        return not isListing and isAsked(path, textAt(cast(u64, texts) + path.count + 1))
    }

    func isAsked(path, tag: string)->bool
    {
        var isFiled, isFile, isTagged, isTag: bool
        var at = arguments
        while at < last
        {
            let argument = textAt(at)
            let file     = fileOf(argument)
            let wanted   = tagOf(argument)
            if file.count != 0
            {
                isFiled = true
                isFile  = isFile or holds(path, file)
            }
            else if wanted.count != 0 and wanted[0] == '!'
            {
                if tag.count + 1 == wanted.count and startsAt(wanted, 1, tag) { return false }
            }
            else if wanted.count != 0
            {
                isTagged = true
                isTag    = isTag or tag == wanted
            }

            at += argument.count + 1
        }

        return (isFile or not isFiled) and (isTag or not isTagged)
    }

    // Returns whether the path of a test holds a text.
    func hasFile(list: [*] const u8, size: u64, file: string)->bool
    {
        var place = 0_u64
        while place < size
        {
            if holds(textAt(cast(u64, list + place)), file) { return true }
            place = afterTest(list, place)
        }

        return false
    }

    func refuse(argument: string)
    {
        Text.writeString(2, "error: no '#test' function ran: none matches ")
        Text.writeString(2, argument)
        Text.writeString(2, "\n")
        System.exit(Stop.ExitCode)
    }

    // Returns the place of the test that follows the one at `place`.
    func afterTest(list: [*] const u8, place: u64)->u64
    {
        var next = place
        for 3 { next += textAt(cast(u64, list + next)).count + 1 }
        return next
    }

    func textAt(address: u64)->string
    {
        let text = cast([*] const u8, address)
        var count = 0_u64
        while text[count] != 0 { count += 1 }
        return Swag.makeString(text, count)
    }

    func fileOf(argument: string)->string => after(argument, "swag.test-file=")
    func tagOf(argument: string)->string => after(argument, "swag.test-tag=")

    // Returns what follows a prefix, or nothing.
    func after(text, prefix: string)->string
    {
        if text.count < prefix.count or not startsAt(text, 0, prefix) { return "" }
        return Swag.makeString(text.buffer + prefix.count, text.count - prefix.count)
    }

    func holds(path, part: string)->bool
    {
        var at = 0_u64
        while at + part.count <= path.count
        {
            if startsAt(path, at, part) { return true }
            at += 1
        }

        return false
    }

    // Returns whether `text`, which is long enough, has a part at a place.
    func startsAt(text: string, at: u64, part: string)->bool
    {
        for i in part.count
        {
            if text[at + i] != part[i] { return false }
        }

        return true
    }

    func begin(text: [*] const u8, count: u64)
    {
        name = Swag.makeString(text, count)
        writeEvent("start")
        hasFailed = 0
        executed  += 1
        isRunning = true
    }

    func end()
    {
        isRunning = false
        let isPassed = Swag.atomicLoad(ref hasFailed) == 0
        failed += isPassed ? 0 : 1
        writeEvent(isPassed ? "pass" : "fail")
    }

    // Ends the test that runs, which stops the process: the next ones could wait for what it holds.
    func abandon()
    {
        if not isRunning { return; }
        hasFailed = 1
        end()
        writeTally()
    }

    func finish()
    {
        writeTally()
        if failed != 0 { System.exit(Stop.ExitCode) }
    }

    func writeTally()
    {
        var line: [96] u8
        let at = Text.append(line, writeCounts(line, Text.append(line, 0, "[swag.test] ")), "\n")
        Text.write(1, line, at)
    }

    func writeCounts(line: [..] u8, from: u64)->u64
    {
        var at = Text.append(line, from, "executed=")
        at = Text.append(line, Text.appendUnsigned(line, at, cast(u64, executed)), " failed=")
        return Text.appendUnsigned(line, at, cast(u64, failed))
    }

    func writeEvent(event: string)
    {
        var line: [96] u8
        var at = Text.append(line, Text.append(line, 0, "[swag.test] event="), event)
        at = Text.append(line, writeCounts(line, Text.append(line, at, " ")), " name=")
        Text.write(1, line, at)
        Text.writeString(1, name)
        Text.writeString(1, "\n")
    }
}
"""
