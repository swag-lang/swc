#global private

// Advent of Code 2024 Day 17: 3-bit computer with 8 opcodes, 3 registers
// (A, B, C) and a combo-operand scheme. Run the program, collect outputs.
// Part 1: comma-separated output. Part 2: find initial A that makes the
// program output itself (solved by reverse-engineering the loop).
// Exercises: #[Swag.Inline] on mtd (the fix), impl with array indexing,
// nested inline mtd calls, bitwise XOR/shift on registers.

const SampleProg = "0,1,5,4,3,0"
const SampleRegA = 729_u64

const SmallProg = "2,6"
const SmallRegA = 0_u64
const SmallRegC = 9_u64

const XorProg = "1,7"
const XorRegB = 29_u64

// ---------------------------------------------------------------------------
// CPU
// ---------------------------------------------------------------------------

const MaxMem = 32_u32
const MaxOut = 64_u32

struct Cpu
{
    mem:    [MaxMem] u8
    memLen: u32
    regs:   [3] u64     // A=0, B=1, C=2
    ip:     u32
    out:    [MaxOut] u8
    outLen: u32
}

impl Cpu
{
    // Inline mtd with array access — exercises the fix
    #[Swag.Inline]
    mtd fetch()->u8
    {
        let v = me.mem[me.ip]
        me.ip += 1
        return v
    }

    // Nested inline mtd: combo reads regs through me
    #[Swag.Inline]
    mtd combo(operand: u8)->u64
    {
        if operand <= 3
        {
            return cast(u64, operand)
        }
        return me.regs[operand - 4]
    }

    mtd emit(val: u8)
    {
        me.out[me.outLen] = val
        me.outLen         += 1
    }

    mtd reset(a: u64, b: u64, c: u64)
    {
        me.regs[0] = a
        me.regs[1] = b
        me.regs[2] = c
        me.ip      = 0
        me.outLen  = 0
    }
}

// ---------------------------------------------------------------------------
// Execution
// ---------------------------------------------------------------------------

func run(cpu: *Cpu)
{
    for
    {
        if cpu.ip >= cpu.memLen
        {
            break
        }

        let op  = cpu.fetch()
        let arg = cpu.fetch()

        if op == 0     // adv: A >>= combo
        {
            cpu.regs[0] = cpu.regs[0] >> cast(u8, cpu.combo(arg))
        }
        else if op == 1     // bxl: B ^= literal
        {
            cpu.regs[1] ^= cast(u64, arg)
        }
        else if op == 2     // bst: B = combo % 8
        {
            cpu.regs[1] = cpu.combo(arg) % 8
        }
        else if op == 3     // jnz: jump if A != 0
        {
            if cpu.regs[0] != 0
            {
                cpu.ip = cast(u32, arg)
            }
        }
        else if op == 4     // bxc: B ^= C
        {
            cpu.regs[1] = cpu.regs[1] ^ cpu.regs[2]
        }
        else if op == 5     // out: output combo % 8
        {
            cpu.emit(cast(u8, (cpu.combo(arg) % 8)))
        }
        else if op == 6     // bdv: B = A >> combo
        {
            cpu.regs[1] = cpu.regs[0] >> cast(u8, cpu.combo(arg))
        }
        else if op == 7     // cdv: C = A >> combo
        {
            cpu.regs[2] = cpu.regs[0] >> cast(u8, cpu.combo(arg))
        }
    }
}

// ---------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------

func parseProgram(text: string, cpu: *Cpu)
{
    let bytes = cast([..] const u8, text)
    cpu.memLen = 0
    var pos: u32
    for
    {
        if pos >= bytes.count
        {
            break
        }
        let ch = bytes[pos]
        if ch >= '0' and ch <= '9'
        {
            cpu.mem[cpu.memLen] = ch - '0'
            cpu.memLen += 1
        }
        pos += 1
    }
}

// ---------------------------------------------------------------------------
// Output comparison
// ---------------------------------------------------------------------------

func outputEquals(cpu: *Cpu, expected: [*] u8, len: u32)->bool
{
    if cpu.outLen != len
    {
        return false
    }
    for i in len
    {
        if cpu.out[i] != expected[i]
        {
            return false
        }
    }
    return true
}

func outputMatchesProgram(cpu: *Cpu)->bool
{
    return outputEquals(cpu, ref cpu.mem[0], cpu.memLen)
}

// ---------------------------------------------------------------------------
// Part 2: reverse search for A that produces self-output
// ---------------------------------------------------------------------------

func findSelfOutputA(cpu: *Cpu, maxSearch: u64)->u64
{
    for a in maxSearch
    {
        cpu.reset(cast(u64, a), 0, 0)
        run(cpu)
        if outputMatchesProgram(cpu)
        {
            return cast(u64, a)
        }
    }
    return 0
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

// Basic parsing
#test
{
    var cpu: Cpu
    parseProgram(SampleProg, ref cpu)
    Swag.require(cpu.memLen == 6_u32)
    Swag.require(cpu.mem[0] == 0)
    Swag.require(cpu.mem[1] == 1)
    Swag.require(cpu.mem[5] == 0)
}

// Inline mtd: fetch advances ip
#test
{
    var cpu: Cpu
    parseProgram(SampleProg, ref cpu)
    cpu.ip = 0
    let v0 = cpu.fetch()
    Swag.require(v0 == 0)
    Swag.require(cpu.ip == 1_u32)
    let v1 = cpu.fetch()
    Swag.require(v1 == 1)
    Swag.require(cpu.ip == 2_u32)
}

// Inline mtd: combo operand
#test
{
    var cpu: Cpu
    cpu.regs[0] = 100
    cpu.regs[1] = 200
    cpu.regs[2] = 300
    Swag.require(cpu.combo(0) == 0_u64)
    Swag.require(cpu.combo(3) == 3_u64)
    Swag.require(cpu.combo(4) == 100_u64)
    Swag.require(cpu.combo(5) == 200_u64)
    Swag.require(cpu.combo(6) == 300_u64)
}

// Small example: program 2,6 with C=9 → B = 9%8 = 1
#test
{
    var cpu: Cpu
    parseProgram(SmallProg, ref cpu)
    cpu.reset(SmallRegA, 0, SmallRegC)
    run(ref cpu)
    Swag.require(cpu.regs[1] == 1_u64)
}

// XOR example: program 1,7 with B=29 → B = 29^7 = 26
#test
{
    var cpu: Cpu
    parseProgram(XorProg, ref cpu)
    cpu.reset(0, XorRegB, 0)
    run(ref cpu)
    Swag.require(cpu.regs[1] == 26_u64)
}

// Sample: A=729, prog=0,1,5,4,3,0 → output 4,6,3,5,6,3,5,2,1,0
#test
{
    var cpu: Cpu
    parseProgram(SampleProg, ref cpu)
    cpu.reset(SampleRegA, 0, 0)
    run(ref cpu)
    var expected: [10] u8 = [4, 6, 3, 5, 6, 3, 5, 2, 1, 0]
    Swag.require(outputEquals(ref cpu, ref expected[0], 10))
}

// Emit test
#test
{
    var cpu: Cpu
    cpu.emit(7)
    cpu.emit(3)
    cpu.emit(1)
    Swag.require(cpu.outLen == 3_u32)
    Swag.require(cpu.out[0] == 7)
    Swag.require(cpu.out[1] == 3)
    Swag.require(cpu.out[2] == 1)
}

// Reset clears output and sets registers
#test
{
    var cpu: Cpu
    cpu.emit(1)
    cpu.emit(2)
    cpu.reset(10, 20, 30)
    Swag.require(cpu.outLen == 0_u32)
    Swag.require(cpu.regs[0] == 10_u64)
    Swag.require(cpu.regs[1] == 20_u64)
    Swag.require(cpu.regs[2] == 30_u64)
    Swag.require(cpu.ip == 0_u32)
}

// Self-output search: prog=0,3,5,4,3,0 with A=117440 outputs itself
#test
{
    var cpu: Cpu
    parseProgram("0,3,5,4,3,0", ref cpu)
    cpu.reset(117440, 0, 0)
    run(ref cpu)
    Swag.require(outputMatchesProgram(ref cpu))
}

// Bitwise shift: A=1024, adv by 5 → A = 1024 >> 5 = 32
#test
{
    var cpu: Cpu
    parseProgram("0,5", ref cpu)
    cpu.reset(1024, 0, 0)
    cpu.regs[1] = 5
    run(ref cpu)
    Swag.require(cpu.regs[0] == 32_u64)
}
