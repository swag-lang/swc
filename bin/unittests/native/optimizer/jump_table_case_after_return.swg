#global private

// A dispatch loop over many instructions keeps an array of invocation pointers next to a handful
// of loop-carried values. Some instructions return in the middle of the function, so the frame
// release of their return precedes the code of the instructions listed after them, which is
// reached only through the jump table. The allocator took the stack depth of that code from the
// listing, found the frame already released, and reloaded the spilled array address from the
// bottom of the frame, where the array itself lives.

struct Machine
{
    mem: [4] [16] u32
}

#[Swag.NoInline, Swag.Safety(.All, false)]
func run(m: *Machine, code: [*] u32, count: u32)->u32
{
    let first = cast([*] u32, ref m.mem[0][0])
    var mems  = [first, first, first, first]
    for i in count
    {
        mems[i] = cast([*] u32, ref m.mem[i][0])
    }

    var pc = 0_u32
    var a0 = 1_u32
    var a1 = 2_u32
    var a2 = 3_u32
    var a3 = 4_u32
    var a4 = 5_u32
    var a5 = 6_u32
    while true
    {
        switch code[pc]
        {
        case 0:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a0 * a3
            }
            a0 += a1 ^ a2
            pc += 2
        case 1:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a1 * a4
            }
            a1 += a2 ^ a3
            pc += 2
        case 2:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a2 * a5
            }
            a2 += a3 ^ a4
            pc += 2
        case 3:
            return a3 + a2
        case 4:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a4 * a1
            }
            a4 += a5 ^ a0
            pc += 2
        case 5:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a5 * a2
            }
            a5 += a0 ^ a1
            pc += 2
        case 6:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a0 * a3
            }
            a0 += a1 ^ a2
            pc += 2
        case 7:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a1 * a4
            }
            a1 += a2 ^ a3
            pc += 2
        case 8:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a2 * a5
            }
            a2 += a3 ^ a4
            pc += 2
        case 9:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a3 * a0
            }
            a3 += a4 ^ a5
            pc += 2
        case 10:
            return a4 + a3
        case 11:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a5 * a2
            }
            a5 += a0 ^ a1
            pc += 2
        case 12:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a0 * a3
            }
            a0 += a1 ^ a2
            pc += 2
        case 13:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a1 * a4
            }
            a1 += a2 ^ a3
            pc += 2
        case 14:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a2 * a5
            }
            a2 += a3 ^ a4
            pc += 2
        case 15:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a3 * a0
            }
            a3 += a4 ^ a5
            pc += 2
        case 16:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a4 * a1
            }
            a4 += a5 ^ a0
            pc += 2
        case 17:
            return a5 + a4
        case 18:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a0 * a3
            }
            a0 += a1 ^ a2
            pc += 2
        case 19:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a1 * a4
            }
            a1 += a2 ^ a3
            pc += 2
        case 20:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a2 * a5
            }
            a2 += a3 ^ a4
            pc += 2
        case 21:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a3 * a0
            }
            a3 += a4 ^ a5
            pc += 2
        case 22:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a4 * a1
            }
            a4 += a5 ^ a0
            pc += 2
        case 23:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a5 * a2
            }
            a5 += a0 ^ a1
            pc += 2
        case 24:
            return a0 + a5
        case 25:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a1 * a4
            }
            a1 += a2 ^ a3
            pc += 2
        case 26:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a2 * a5
            }
            a2 += a3 ^ a4
            pc += 2
        case 27:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a3 * a0
            }
            a3 += a4 ^ a5
            pc += 2
        case 28:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a4 * a1
            }
            a4 += a5 ^ a0
            pc += 2
        case 29:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a5 * a2
            }
            a5 += a0 ^ a1
            pc += 2
        case 30:
            for lane in count
            {
                mems[lane][code[pc + 1]] += a0 * a3
            }
            a0 += a1 ^ a2
            pc += 2
        case 31:
            return a1 + a0
        default:
            return pc
        }
    }

    return 0
}

#test
{
    var m:    Machine
    var code: [128] u32
    var n = 0
    for c in 32
    {
        if c % 7 == 3
        {
            continue
        }

        code[n]     = c
        code[n + 1] = c & 15
        n           += 2
    }

    code[n] = 3
    let result = run(ref m, cast([*] u32, ref code[0]), 4)
    var sum    = 0_u32
    for lane in 4
    {
        for i in 16
        {
            sum = sum * #wrap 31 + #wrap m.mem[lane][i]
        }
    }

    Swag.require(result == 167)
    Swag.require(sum == 3832882040)
}
