#global #[Swag.StrictSafety]
#global private

// Requires `asm` to hold exactly these hexadecimal bytes, and empties it.
//
// The expected bytes come from the GNU assembler, for the instruction in the comment of each line.
func require(asm: *X64.Assembler, expected: string)
{
    const Digits = "0123456789ABCDEF"
    asm.finish()
    Swag.require(asm.code.count * 3 == expected.count + 1, expected)
    for value, i in asm.code
    {
        Swag.require(expected[i * 3] == Digits[value >> 4] and expected[i * 3 + 1] == Digits[value & 15], expected)
    }

    asm.clear()
}

// Every kind of address: `rsp`, `rbp`, `r12` and `r13` have forms of their own.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.lea(true, Rdx, Mem{base: Rax})
    require(ref asm, "48 8D 10")     // lea rdx,[rax]
    asm.lea(true, Rdx, Mem{base: Rax, disp: 8})
    require(ref asm, "48 8D 50 08")     // lea rdx,[rax+8]
    asm.lea(true, Rdx, Mem{base: Rax, disp: -128})
    require(ref asm, "48 8D 50 80")     // lea rdx,[rax-128]
    asm.lea(true, Rdx, Mem{base: Rax, disp: 128})
    require(ref asm, "48 8D 90 80 00 00 00")     // lea rdx,[rax+128]
    asm.lea(true, Rdx, Mem{base: Rax, disp: 305419896})
    require(ref asm, "48 8D 90 78 56 34 12")     // lea rdx,[rax+305419896]
    asm.lea(true, Rdx, Mem{base: Rsp})
    require(ref asm, "48 8D 14 24")     // lea rdx,[rsp]
    asm.lea(true, Rdx, Mem{base: Rsp, disp: 8})
    require(ref asm, "48 8D 54 24 08")     // lea rdx,[rsp+8]
    asm.lea(true, Rdx, Mem{base: Rsp, disp: -128})
    require(ref asm, "48 8D 54 24 80")     // lea rdx,[rsp-128]
    asm.lea(true, Rdx, Mem{base: Rsp, disp: 128})
    require(ref asm, "48 8D 94 24 80 00 00 00")     // lea rdx,[rsp+128]
    asm.lea(true, Rdx, Mem{base: Rsp, disp: 305419896})
    require(ref asm, "48 8D 94 24 78 56 34 12")     // lea rdx,[rsp+305419896]
    asm.lea(true, Rdx, Mem{base: Rbp})
    require(ref asm, "48 8D 55 00")     // lea rdx,[rbp]
    asm.lea(true, Rdx, Mem{base: Rbp, disp: 8})
    require(ref asm, "48 8D 55 08")     // lea rdx,[rbp+8]
    asm.lea(true, Rdx, Mem{base: Rbp, disp: -128})
    require(ref asm, "48 8D 55 80")     // lea rdx,[rbp-128]
    asm.lea(true, Rdx, Mem{base: Rbp, disp: 128})
    require(ref asm, "48 8D 95 80 00 00 00")     // lea rdx,[rbp+128]
    asm.lea(true, Rdx, Mem{base: Rbp, disp: 305419896})
    require(ref asm, "48 8D 95 78 56 34 12")     // lea rdx,[rbp+305419896]
    asm.lea(true, Rdx, Mem{base: R12})
    require(ref asm, "49 8D 14 24")     // lea rdx,[r12]
    asm.lea(true, Rdx, Mem{base: R12, disp: 8})
    require(ref asm, "49 8D 54 24 08")     // lea rdx,[r12+8]
    asm.lea(true, Rdx, Mem{base: R12, disp: -128})
    require(ref asm, "49 8D 54 24 80")     // lea rdx,[r12-128]
    asm.lea(true, Rdx, Mem{base: R12, disp: 128})
    require(ref asm, "49 8D 94 24 80 00 00 00")     // lea rdx,[r12+128]
    asm.lea(true, Rdx, Mem{base: R12, disp: 305419896})
    require(ref asm, "49 8D 94 24 78 56 34 12")     // lea rdx,[r12+305419896]
    asm.lea(true, Rdx, Mem{base: R13})
    require(ref asm, "49 8D 55 00")     // lea rdx,[r13]
    asm.lea(true, Rdx, Mem{base: R13, disp: 8})
    require(ref asm, "49 8D 55 08")     // lea rdx,[r13+8]
    asm.lea(true, Rdx, Mem{base: R13, disp: -128})
    require(ref asm, "49 8D 55 80")     // lea rdx,[r13-128]
    asm.lea(true, Rdx, Mem{base: R13, disp: 128})
    require(ref asm, "49 8D 95 80 00 00 00")     // lea rdx,[r13+128]
    asm.lea(true, Rdx, Mem{base: R13, disp: 305419896})
    require(ref asm, "49 8D 95 78 56 34 12")     // lea rdx,[r13+305419896]
    asm.lea(true, Rdx, Mem{base: R15})
    require(ref asm, "49 8D 17")     // lea rdx,[r15]
    asm.lea(true, Rdx, Mem{base: R15, disp: 8})
    require(ref asm, "49 8D 57 08")     // lea rdx,[r15+8]
    asm.lea(true, Rdx, Mem{base: R15, disp: -128})
    require(ref asm, "49 8D 57 80")     // lea rdx,[r15-128]
    asm.lea(true, Rdx, Mem{base: R15, disp: 128})
    require(ref asm, "49 8D 97 80 00 00 00")     // lea rdx,[r15+128]
    asm.lea(true, Rdx, Mem{base: R15, disp: 305419896})
    require(ref asm, "49 8D 97 78 56 34 12")     // lea rdx,[r15+305419896]
    asm.lea(true, R9, Mem{base: Rax, index: Rcx, scale: 0})
    require(ref asm, "4C 8D 0C 08")     // lea r9,[rax+rcx*1]
    asm.lea(true, R9, Mem{base: Rbp, index: Rcx, scale: 3})
    require(ref asm, "4C 8D 4C CD 00")     // lea r9,[rbp+rcx*8]
    asm.lea(true, R9, Mem{base: R13, index: R14, scale: 2})
    require(ref asm, "4F 8D 4C B5 00")     // lea r9,[r13+r14*4]
    asm.lea(true, R9, Mem{base: Rsp, index: Rbp, scale: 1, disp: 16})
    require(ref asm, "4C 8D 4C 6C 10")     // lea r9,[rsp+rbp*2+16]
    asm.lea(true, R9, Mem{base: R12, index: R13, scale: 3, disp: -8})
    require(ref asm, "4F 8D 4C EC F8")     // lea r9,[r12+r13*8-8]
    asm.lea(true, R9, Mem{base: R13, index: R12, scale: 0, disp: 1000})
    require(ref asm, "4F 8D 8C 25 E8 03 00 00")     // lea r9,[r13+r12*1+1000]
    asm.lea(true, R9, Mem{base: Rsp, index: R12, scale: 3})
    require(ref asm, "4E 8D 0C E4")     // lea r9,[rsp+r12*8]
    asm.lea(true, R9, Mem{index: Rcx, scale: 3})
    require(ref asm, "4C 8D 0C CD 00 00 00 00")     // lea r9,[rcx*8]
    asm.lea(true, R9, Mem{index: R13, scale: 2, disp: 64})
    require(ref asm, "4E 8D 0C AD 40 00 00 00")     // lea r9,[r13*4+64]
}

// Big-endian loads and stores, including the register extensions of an indexed address.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.moveSwapped(1, R9, Mem{base: R13, index: R14, scale: 2}, isStore: true)
    require(ref asm, "66 47 0F 38 F1 4C B5 00")     // movbe [r13+r14*4],r9w
    asm.moveSwapped(2, Rdx, Mem{base: Rax}, isStore: true)
    require(ref asm, "0F 38 F1 10")     // movbe [rax],edx
    asm.moveSwapped(3, Rcx, Mem{base: R12, disp: 8}, isStore: true)
    require(ref asm, "49 0F 38 F1 4C 24 08")     // movbe [r12+8],rcx
    asm.moveSwapped(2, R9, Mem{base: R15}, isStore: false)
    require(ref asm, "45 0F 38 F0 0F")     // movbe r9d,[r15]
    asm.moveSwapped(3, Rax, Mem{base: Rbp, disp: -8}, isStore: false)
    require(ref asm, "48 0F 38 F0 45 F8")     // movbe rax,[rbp-8]
}

// Moves and constants.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.mov(true, Rax, R15)
    require(ref asm, "49 8B C7")     // mov rax,r15
    asm.mov(true, R15, Rax)
    require(ref asm, "4C 8B F8")     // mov r15,rax
    asm.mov(false, Rbx, Rdi)
    require(ref asm, "8B DF")     // mov ebx,edi
    asm.mov(false, R8, Rcx)
    require(ref asm, "44 8B C1")     // mov r8d,ecx
    asm.movImm(Rax, 0)
    require(ref asm, "33 C0")     // xor eax,eax
    asm.movImm(R9, 0)
    require(ref asm, "45 33 C9")     // xor r9d,r9d
    asm.movImm(Rcx, 0, keepFlags: true)
    require(ref asm, "B9 00 00 00 00")     // mov ecx,0
    asm.movImm(R12, 0xFFFF_FFFF)
    require(ref asm, "41 BC FF FF FF FF")     // mov r12d,0xffffffff
    asm.movImm(Rsi, 0xFFFF_FFFF_FFFF_FFFE)
    require(ref asm, "48 C7 C6 FE FF FF FF")     // mov rsi,-2
    asm.movImm(R10, 0x1234_5678_9ABC_DEF0)
    require(ref asm, "49 BA F0 DE BC 9A 78 56 34 12")     // movabs r10,0x123456789abcdef0
}

// Arithmetic between registers, memory and constants.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.alu(.Add, true, R8, regOperand(Rbx))
    require(ref asm, "4C 03 C3")     // add r8,rbx
    asm.alu(.Add, false, Rbp, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 03 6C D5 FC")     // add ebp,[r13+rdx*8-4]
    asm.aluStore(.Add, true, Mem{base: Rsp, disp: 8}, R11)
    require(ref asm, "4C 01 5C 24 08")     // add [rsp+8],r11
    asm.aluImm(.Add, true, regOperand(R12), -7)
    require(ref asm, "49 83 C4 F9")     // add r12,-7
    asm.aluImm(.Add, false, regOperand(Rax), 1000)
    require(ref asm, "05 E8 03 00 00")     // add eax,1000
    asm.aluImm(.Add, true, memOperand(Mem{base: Rsp, disp: 8}), 0x12345)
    require(ref asm, "48 81 44 24 08 45 23 01 00")     // add qword ptr [rsp+8],0x12345
    asm.alu(.Or, true, R8, regOperand(Rbx))
    require(ref asm, "4C 0B C3")     // or r8,rbx
    asm.alu(.Or, false, Rbp, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 0B 6C D5 FC")     // or ebp,[r13+rdx*8-4]
    asm.aluStore(.Or, true, Mem{base: Rsp, disp: 8}, R11)
    require(ref asm, "4C 09 5C 24 08")     // or [rsp+8],r11
    asm.aluImm(.Or, true, regOperand(R12), -7)
    require(ref asm, "49 83 CC F9")     // or r12,-7
    asm.aluImm(.Or, false, regOperand(Rax), 1000)
    require(ref asm, "0D E8 03 00 00")     // or eax,1000
    asm.aluImm(.Or, true, memOperand(Mem{base: Rsp, disp: 8}), 0x12345)
    require(ref asm, "48 81 4C 24 08 45 23 01 00")     // or qword ptr [rsp+8],0x12345
    asm.alu(.And, true, R8, regOperand(Rbx))
    require(ref asm, "4C 23 C3")     // and r8,rbx
    asm.alu(.And, false, Rbp, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 23 6C D5 FC")     // and ebp,[r13+rdx*8-4]
    asm.aluStore(.And, true, Mem{base: Rsp, disp: 8}, R11)
    require(ref asm, "4C 21 5C 24 08")     // and [rsp+8],r11
    asm.aluImm(.And, true, regOperand(R12), -7)
    require(ref asm, "49 83 E4 F9")     // and r12,-7
    asm.aluImm(.And, false, regOperand(Rax), 1000)
    require(ref asm, "25 E8 03 00 00")     // and eax,1000
    asm.aluImm(.And, true, memOperand(Mem{base: Rsp, disp: 8}), 0x12345)
    require(ref asm, "48 81 64 24 08 45 23 01 00")     // and qword ptr [rsp+8],0x12345
    asm.alu(.Sub, true, R8, regOperand(Rbx))
    require(ref asm, "4C 2B C3")     // sub r8,rbx
    asm.alu(.Sub, false, Rbp, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 2B 6C D5 FC")     // sub ebp,[r13+rdx*8-4]
    asm.aluStore(.Sub, true, Mem{base: Rsp, disp: 8}, R11)
    require(ref asm, "4C 29 5C 24 08")     // sub [rsp+8],r11
    asm.aluImm(.Sub, true, regOperand(R12), -7)
    require(ref asm, "49 83 EC F9")     // sub r12,-7
    asm.aluImm(.Sub, false, regOperand(Rax), 1000)
    require(ref asm, "2D E8 03 00 00")     // sub eax,1000
    asm.aluImm(.Sub, true, memOperand(Mem{base: Rsp, disp: 8}), 0x12345)
    require(ref asm, "48 81 6C 24 08 45 23 01 00")     // sub qword ptr [rsp+8],0x12345
    asm.alu(.Xor, true, R8, regOperand(Rbx))
    require(ref asm, "4C 33 C3")     // xor r8,rbx
    asm.alu(.Xor, false, Rbp, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 33 6C D5 FC")     // xor ebp,[r13+rdx*8-4]
    asm.aluStore(.Xor, true, Mem{base: Rsp, disp: 8}, R11)
    require(ref asm, "4C 31 5C 24 08")     // xor [rsp+8],r11
    asm.aluImm(.Xor, true, regOperand(R12), -7)
    require(ref asm, "49 83 F4 F9")     // xor r12,-7
    asm.aluImm(.Xor, false, regOperand(Rax), 1000)
    require(ref asm, "35 E8 03 00 00")     // xor eax,1000
    asm.aluImm(.Xor, true, memOperand(Mem{base: Rsp, disp: 8}), 0x12345)
    require(ref asm, "48 81 74 24 08 45 23 01 00")     // xor qword ptr [rsp+8],0x12345
    asm.alu(.Cmp, true, R8, regOperand(Rbx))
    require(ref asm, "4C 3B C3")     // cmp r8,rbx
    asm.alu(.Cmp, false, Rbp, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 3B 6C D5 FC")     // cmp ebp,[r13+rdx*8-4]
    asm.aluImm(.Cmp, true, regOperand(R12), -7)
    require(ref asm, "49 83 FC F9")     // cmp r12,-7
    asm.aluImm(.Cmp, false, regOperand(Rax), 1000)
    require(ref asm, "3D E8 03 00 00")     // cmp eax,1000
    asm.aluImm(.Cmp, true, memOperand(Mem{base: Rsp, disp: 8}), 0x12345)
    require(ref asm, "48 81 7C 24 08 45 23 01 00")     // cmp qword ptr [rsp+8],0x12345
    asm.imul(true, R14, regOperand(Rsi))
    require(ref asm, "4C 0F AF F6")     // imul r14,rsi
    asm.imul(false, Rdi, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "41 0F AF 7C D5 FC")     // imul edi,[r13+rdx*8-4]
    asm.imulImm(true, Rax, regOperand(R9), 100)
    require(ref asm, "49 6B C1 64")     // imul rax,r9,100
    asm.imulImm(false, R10, regOperand(Rcx), 100000)
    require(ref asm, "44 69 D1 A0 86 01 00")     // imul r10d,ecx,100000
    asm.unary(2, true, regOperand(R11))
    require(ref asm, "49 F7 D3")     // not r11
    asm.unary(2, false, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "F7 54 24 08")     // not dword ptr [rsp+8]
    asm.unary(3, true, regOperand(R11))
    require(ref asm, "49 F7 DB")     // neg r11
    asm.unary(3, false, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "F7 5C 24 08")     // neg dword ptr [rsp+8]
    asm.unaryNarrow(3, true, Rax)
    require(ref asm, "F6 D8")     // neg al
    asm.unaryNarrow(3, true, Rdi)
    require(ref asm, "40 F6 DF")     // neg dil, not bh
    asm.unaryNarrow(3, true, R11)
    require(ref asm, "41 F6 DB")     // neg r11b
    asm.unaryNarrow(3, false, Rax)
    require(ref asm, "66 F7 D8")     // neg ax
    asm.unaryNarrow(3, false, R11)
    require(ref asm, "66 41 F7 DB")     // neg r11w
    asm.unary(4, true, regOperand(R11))
    require(ref asm, "49 F7 E3")     // mul r11
    asm.unary(4, false, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "F7 64 24 08")     // mul dword ptr [rsp+8]
    asm.unary(5, true, regOperand(R11))
    require(ref asm, "49 F7 EB")     // imul r11
    asm.unary(5, false, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "F7 6C 24 08")     // imul dword ptr [rsp+8]
    asm.unary(6, true, regOperand(R11))
    require(ref asm, "49 F7 F3")     // div r11
    asm.unary(6, false, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "F7 74 24 08")     // div dword ptr [rsp+8]
    asm.unary(7, true, regOperand(R11))
    require(ref asm, "49 F7 FB")     // idiv r11
    asm.unary(7, false, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "F7 7C 24 08")     // idiv dword ptr [rsp+8]
    asm.shiftImm(.Shl, true, regOperand(R13), 1)
    require(ref asm, "49 D1 E5")     // shl r13,1
    asm.shiftImm(.Shl, false, regOperand(Rdx), 31)
    require(ref asm, "C1 E2 1F")     // shl edx,31
    asm.shiftImm(.Shr, true, regOperand(R13), 1)
    require(ref asm, "49 D1 ED")     // shr r13,1
    asm.shiftImm(.Shr, false, regOperand(Rdx), 31)
    require(ref asm, "C1 EA 1F")     // shr edx,31
    asm.shiftImm(.Sar, true, regOperand(R13), 1)
    require(ref asm, "49 D1 FD")     // sar r13,1
    asm.shiftImm(.Sar, false, regOperand(Rdx), 31)
    require(ref asm, "C1 FA 1F")     // sar edx,31
    asm.shiftBy(.Shl, true, R8, regOperand(R9), R11)
    require(ref asm, "C4 42 A1 F7 C1")     // shlx r8,r9,r11
    asm.shiftBy(.Shl, false, Rbx, memOperand(Mem{base: Rsp, disp: 8}), Rsi)
    require(ref asm, "C4 E2 49 F7 5C 24 08")     // shlx ebx,dword ptr [rsp+8],esi
    asm.shiftBy(.Shr, true, R13, regOperand(Rdi), R9)
    require(ref asm, "C4 62 B3 F7 EF")     // shrx r13,rdi,r9
    asm.shiftBy(.Sar, false, Rax, regOperand(R10), Rcx)
    require(ref asm, "C4 C2 72 F7 C2")     // sarx eax,r10d,ecx
}

// Comparisons. The bytes of `rsp` to `rdi` need a prefix.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.compare(0, Rsi, regOperand(Rbx))
    require(ref asm, "40 3A F3")     // cmp sil,bl
    asm.compare(0, Rbx, regOperand(Rdi))
    require(ref asm, "40 3A DF")     // cmp bl,dil
    asm.compare(0, R9, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "44 3A 4C 24 08")     // cmp r9b,[rsp+8]
    asm.compareImm(0, regOperand(Rbp), 100)
    require(ref asm, "40 80 FD 64")     // cmp bpl,100
    asm.compareImm(0, memOperand(Mem{base: Rsp, disp: 8}), -1)
    require(ref asm, "80 7C 24 08 FF")     // cmp byte ptr [rsp+8],-1
    asm.testSelf(0, Rdi)
    require(ref asm, "40 84 FF")     // test dil,dil
    asm.testSelf(0, R12)
    require(ref asm, "45 84 E4")     // test r12b,r12b
    asm.compare(1, Rsi, regOperand(Rbx))
    require(ref asm, "66 3B F3")     // cmp si,bx
    asm.compare(1, Rbx, regOperand(Rdi))
    require(ref asm, "66 3B DF")     // cmp bx,di
    asm.compare(1, R9, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "66 44 3B 4C 24 08")     // cmp r9w,[rsp+8]
    asm.compareImm(1, regOperand(Rbp), 100)
    require(ref asm, "66 83 FD 64")     // cmp bp,100
    asm.compareImm(1, memOperand(Mem{base: Rsp, disp: 8}), -1)
    require(ref asm, "66 83 7C 24 08 FF")     // cmp word ptr [rsp+8],-1
    asm.compareImm(1, memOperand(Mem{base: Rsp, disp: 8}), 1000)
    require(ref asm, "66 81 7C 24 08 E8 03")     // cmp word ptr [rsp+8],1000
    asm.testSelf(1, Rdi)
    require(ref asm, "66 85 FF")     // test di,di
    asm.testSelf(1, R12)
    require(ref asm, "66 45 85 E4")     // test r12w,r12w
    asm.compare(2, Rsi, regOperand(Rbx))
    require(ref asm, "3B F3")     // cmp esi,ebx
    asm.compare(2, Rbx, regOperand(Rdi))
    require(ref asm, "3B DF")     // cmp ebx,edi
    asm.compare(2, R9, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "44 3B 4C 24 08")     // cmp r9d,[rsp+8]
    asm.compareImm(2, regOperand(Rbp), 100)
    require(ref asm, "83 FD 64")     // cmp ebp,100
    asm.compareImm(2, memOperand(Mem{base: Rsp, disp: 8}), -1)
    require(ref asm, "83 7C 24 08 FF")     // cmp dword ptr [rsp+8],-1
    asm.compareImm(2, memOperand(Mem{base: Rsp, disp: 8}), 1000)
    require(ref asm, "81 7C 24 08 E8 03 00 00")     // cmp dword ptr [rsp+8],1000
    asm.testSelf(2, Rdi)
    require(ref asm, "85 FF")     // test edi,edi
    asm.testSelf(2, R12)
    require(ref asm, "45 85 E4")     // test r12d,r12d
    asm.compare(3, Rsi, regOperand(Rbx))
    require(ref asm, "48 3B F3")     // cmp rsi,rbx
    asm.compare(3, Rbx, regOperand(Rdi))
    require(ref asm, "48 3B DF")     // cmp rbx,rdi
    asm.compare(3, R9, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "4C 3B 4C 24 08")     // cmp r9,[rsp+8]
    asm.compareImm(3, regOperand(Rbp), 100)
    require(ref asm, "48 83 FD 64")     // cmp rbp,100
    asm.compareImm(3, memOperand(Mem{base: Rsp, disp: 8}), -1)
    require(ref asm, "48 83 7C 24 08 FF")     // cmp qword ptr [rsp+8],-1
    asm.compareImm(3, memOperand(Mem{base: Rsp, disp: 8}), 1000)
    require(ref asm, "48 81 7C 24 08 E8 03 00 00")     // cmp qword ptr [rsp+8],1000
    asm.testSelf(3, Rdi)
    require(ref asm, "48 85 FF")     // test rdi,rdi
    asm.testSelf(3, R12)
    require(ref asm, "4D 85 E4")     // test r12,r12
    asm.test(true, Rax, R8)
    require(ref asm, "4C 85 C0")     // test rax,r8
    asm.compareStore(0, Mem{base: Rsp, disp: 8}, Rsi)
    require(ref asm, "40 38 74 24 08")     // cmp [rsp+8],sil
    asm.compareStore(1, Mem{base: Rsp, disp: 8}, R9)
    require(ref asm, "66 44 39 4C 24 08")     // cmp [rsp+8],r9w
    asm.compareStore(2, Mem{base: Rsp, disp: 8}, Rdi)
    require(ref asm, "39 7C 24 08")     // cmp [rsp+8],edi
    asm.compareStore(3, Mem{base: R12}, R9)
    require(ref asm, "4D 39 0C 24")     // cmp [r12],r9
    asm.update(.Add, 0, Mem{base: Rsp, disp: 8}, Rsi)
    require(ref asm, "40 00 74 24 08")     // add [rsp+8],sil
    asm.update(.Sub, 1, Mem{base: Rsp, disp: 8}, R9)
    require(ref asm, "66 44 29 4C 24 08")     // sub [rsp+8],r9w
    asm.update(.Xor, 2, Mem{base: Rsp, disp: 8}, Rdi)
    require(ref asm, "31 7C 24 08")     // xor [rsp+8],edi
    asm.update(.And, 3, Mem{base: R12}, R9)
    require(ref asm, "4D 21 0C 24")     // and [r12],r9
    asm.updateImm(.Or, 0, Mem{base: Rsp, disp: 8}, 7)
    require(ref asm, "80 4C 24 08 07")     // or byte ptr [rsp+8],7
    asm.updateImm(.Add, 1, Mem{base: Rsp, disp: 8}, -1)
    require(ref asm, "66 83 44 24 08 FF")     // add word ptr [rsp+8],-1
    asm.updateImm(.Sub, 2, Mem{base: Rsp, disp: 8}, 1000)
    require(ref asm, "81 6C 24 08 E8 03 00 00")     // sub dword ptr [rsp+8],1000
    asm.updateImm(.Add, 3, Mem{base: R12}, 1)
    require(ref asm, "49 83 04 24 01")     // add qword ptr [r12],1
    asm.testImm(0, Rsi, 0x20)
    require(ref asm, "40 F6 C6 20")     // test sil,0x20
    asm.testImm(0, R12, -128)
    require(ref asm, "41 F7 C4 80 00 00 00")     // test r12d,0x80
    asm.testImm(2, Rbx, 0x1000)
    require(ref asm, "F7 C3 00 10 00 00")     // test ebx,0x1000
    asm.testImm(2, R9, -256)
    require(ref asm, "41 F7 C1 00 FF FF FF")     // test r9d,0xFFFFFF00
    asm.testImm(3, Rdi, -16)
    require(ref asm, "48 F7 C7 F0 FF FF FF")     // test rdi,-16
    asm.testBoth(0, Rdi, Rbx)
    require(ref asm, "40 84 DF")     // test dil,bl
    asm.testBoth(1, Rsi, R9)
    require(ref asm, "66 44 85 CE")     // test si,r9w
    asm.testBoth(2, R8, Rax)
    require(ref asm, "41 85 C0")     // test r8d,eax
    asm.testBoth(3, Rbx, R12)
    require(ref asm, "4C 85 E3")     // test rbx,r12
}

// Loads, stores and extensions of every width.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.loadZero(0, R13, Mem{base: R13, index: Rdx, scale: 3, disp: -4})
    require(ref asm, "45 0F B6 6C D5 FC")     // movzx r13d,byte ptr [r13+rdx*8-4]
    asm.store(0, Mem{base: Rsp, disp: 8}, Rax)
    require(ref asm, "88 44 24 08")     // mov [rsp+8],al
    asm.store(0, Mem{base: Rsp, disp: 8}, Rsi)
    require(ref asm, "40 88 74 24 08")     // mov [rsp+8],sil
    asm.store(0, Mem{base: Rsp, disp: 8}, R10)
    require(ref asm, "44 88 54 24 08")     // mov [rsp+8],r10b
    asm.storeImm(0, Mem{base: R13, index: Rdx, scale: 3, disp: -4}, 7)
    require(ref asm, "41 C6 44 D5 FC 07")     // mov byte ptr [r13+rdx*8-4],7
    asm.loadZero(1, R13, Mem{base: R13, index: Rdx, scale: 3, disp: -4})
    require(ref asm, "45 0F B7 6C D5 FC")     // movzx r13d,word ptr [r13+rdx*8-4]
    asm.store(1, Mem{base: Rsp, disp: 8}, Rax)
    require(ref asm, "66 89 44 24 08")     // mov [rsp+8],ax
    asm.store(1, Mem{base: Rsp, disp: 8}, Rsi)
    require(ref asm, "66 89 74 24 08")     // mov [rsp+8],si
    asm.store(1, Mem{base: Rsp, disp: 8}, R10)
    require(ref asm, "66 44 89 54 24 08")     // mov [rsp+8],r10w
    asm.storeImm(1, Mem{base: R13, index: Rdx, scale: 3, disp: -4}, 7)
    require(ref asm, "66 41 C7 44 D5 FC 07 00")     // mov word ptr [r13+rdx*8-4],7
    asm.loadZero(2, R13, Mem{base: R13, index: Rdx, scale: 3, disp: -4})
    require(ref asm, "45 8B 6C D5 FC")     // mov r13d,[r13+rdx*8-4]
    asm.store(2, Mem{base: Rsp, disp: 8}, Rax)
    require(ref asm, "89 44 24 08")     // mov [rsp+8],eax
    asm.store(2, Mem{base: Rsp, disp: 8}, Rsi)
    require(ref asm, "89 74 24 08")     // mov [rsp+8],esi
    asm.store(2, Mem{base: Rsp, disp: 8}, R10)
    require(ref asm, "44 89 54 24 08")     // mov [rsp+8],r10d
    asm.storeImm(2, Mem{base: R13, index: Rdx, scale: 3, disp: -4}, 7)
    require(ref asm, "41 C7 44 D5 FC 07 00 00 00")     // mov dword ptr [r13+rdx*8-4],7
    asm.loadZero(3, R13, Mem{base: R13, index: Rdx, scale: 3, disp: -4})
    require(ref asm, "4D 8B 6C D5 FC")     // mov r13,[r13+rdx*8-4]
    asm.store(3, Mem{base: Rsp, disp: 8}, Rax)
    require(ref asm, "48 89 44 24 08")     // mov [rsp+8],rax
    asm.store(3, Mem{base: Rsp, disp: 8}, Rsi)
    require(ref asm, "48 89 74 24 08")     // mov [rsp+8],rsi
    asm.store(3, Mem{base: Rsp, disp: 8}, R10)
    require(ref asm, "4C 89 54 24 08")     // mov [rsp+8],r10
    asm.storeImm(3, Mem{base: R13, index: Rdx, scale: 3, disp: -4}, 7)
    require(ref asm, "49 C7 44 D5 FC 07 00 00 00")     // mov qword ptr [r13+rdx*8-4],7
    Swag.require(not asm.extendHighByte(R8, Rcx))
    Swag.require(not asm.extendHighByte(Rax, Rsp))
    Swag.require(not asm.extendHighByte(Rax, NoReg))
    Swag.require(asm.extendHighByte(Rax, Rax))
    require(ref asm, "0F B6 C4")     // movzx eax,ah
    Swag.require(asm.extendHighByte(Rsi, Rcx))
    require(ref asm, "0F B6 F5")     // movzx esi,ch
    Swag.require(asm.extendHighByte(Rbx, Rdx))
    require(ref asm, "0F B6 DE")     // movzx ebx,dh
    Swag.require(asm.extendHighByte(Rdi, Rbx))
    require(ref asm, "0F B6 FF")     // movzx edi,bh
    asm.extend(false, 0, false, Rdx, regOperand(Rcx))
    require(ref asm, "0F B6 D1")     // movzx edx,cl
    asm.extend(false, 0, false, Rdx, regOperand(Rdi))
    require(ref asm, "40 0F B6 D7")     // movzx edx,dil
    asm.extend(false, 0, false, Rdx, regOperand(R9))
    require(ref asm, "41 0F B6 D1")     // movzx edx,r9b
    asm.extend(false, 0, true, Rdx, regOperand(Rcx))
    require(ref asm, "48 0F B6 D1")     // movzx rdx,cl
    asm.extend(false, 0, true, Rdx, regOperand(Rdi))
    require(ref asm, "48 0F B6 D7")     // movzx rdx,dil
    asm.extend(false, 0, true, Rdx, regOperand(R9))
    require(ref asm, "49 0F B6 D1")     // movzx rdx,r9b
    asm.extend(true, 0, false, Rdx, regOperand(Rcx))
    require(ref asm, "0F BE D1")     // movsx edx,cl
    asm.extend(true, 0, false, Rdx, regOperand(Rdi))
    require(ref asm, "40 0F BE D7")     // movsx edx,dil
    asm.extend(true, 0, false, Rdx, regOperand(R9))
    require(ref asm, "41 0F BE D1")     // movsx edx,r9b
    asm.extend(true, 0, true, Rdx, regOperand(Rcx))
    require(ref asm, "48 0F BE D1")     // movsx rdx,cl
    asm.extend(true, 0, true, Rdx, regOperand(Rdi))
    require(ref asm, "48 0F BE D7")     // movsx rdx,dil
    asm.extend(true, 0, true, Rdx, regOperand(R9))
    require(ref asm, "49 0F BE D1")     // movsx rdx,r9b
    asm.extend(false, 1, false, Rdx, regOperand(Rcx))
    require(ref asm, "0F B7 D1")     // movzx edx,cx
    asm.extend(false, 1, false, Rdx, regOperand(Rdi))
    require(ref asm, "0F B7 D7")     // movzx edx,di
    asm.extend(false, 1, false, Rdx, regOperand(R9))
    require(ref asm, "41 0F B7 D1")     // movzx edx,r9w
    asm.extend(false, 1, true, Rdx, regOperand(Rcx))
    require(ref asm, "48 0F B7 D1")     // movzx rdx,cx
    asm.extend(false, 1, true, Rdx, regOperand(Rdi))
    require(ref asm, "48 0F B7 D7")     // movzx rdx,di
    asm.extend(false, 1, true, Rdx, regOperand(R9))
    require(ref asm, "49 0F B7 D1")     // movzx rdx,r9w
    asm.extend(true, 1, false, Rdx, regOperand(Rcx))
    require(ref asm, "0F BF D1")     // movsx edx,cx
    asm.extend(true, 1, false, Rdx, regOperand(Rdi))
    require(ref asm, "0F BF D7")     // movsx edx,di
    asm.extend(true, 1, false, Rdx, regOperand(R9))
    require(ref asm, "41 0F BF D1")     // movsx edx,r9w
    asm.extend(true, 1, true, Rdx, regOperand(Rcx))
    require(ref asm, "48 0F BF D1")     // movsx rdx,cx
    asm.extend(true, 1, true, Rdx, regOperand(Rdi))
    require(ref asm, "48 0F BF D7")     // movsx rdx,di
    asm.extend(true, 1, true, Rdx, regOperand(R9))
    require(ref asm, "49 0F BF D1")     // movsx rdx,r9w
    asm.extend(true, 0, true, R15, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "4D 0F BE 7C D5 FC")     // movsx r15,byte ptr [r13+rdx*8-4]
    asm.extendDword(R8, regOperand(Rax))
    require(ref asm, "4C 63 C0")     // movsxd r8,eax
    asm.extendDword(Rcx, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "48 63 4C 24 08")     // movsxd rcx,dword ptr [rsp+8]
}

// Conditions, stack and control flow.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.setcc(.Below, Rax)
    require(ref asm, "0F 92 C0")     // setb al
    asm.cmov(.Below, true, Rax, regOperand(R9))
    require(ref asm, "49 0F 42 C1")     // cmovb rax,r9
    asm.cmov(.Below, false, R11, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "44 0F 42 5C 24 08")     // cmovb r11d,[rsp+8]
    asm.setcc(.Greater, Rsi)
    require(ref asm, "40 0F 9F C6")     // setg sil
    asm.cmov(.Greater, true, Rsi, regOperand(R9))
    require(ref asm, "49 0F 4F F1")     // cmovg rsi,r9
    asm.cmov(.Greater, false, R11, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "44 0F 4F 5C 24 08")     // cmovg r11d,[rsp+8]
    asm.setcc(.Parity, R14)
    require(ref asm, "41 0F 9A C6")     // setp r14b
    asm.cmov(.Parity, true, R14, regOperand(R9))
    require(ref asm, "4D 0F 4A F1")     // cmovp r14,r9
    asm.cmov(.Parity, false, R11, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "44 0F 4A 5C 24 08")     // cmovp r11d,[rsp+8]
    asm.push(Rbx)
    require(ref asm, "53")     // push rbx
    asm.pop(Rbx)
    require(ref asm, "5B")     // pop rbx
    asm.push(R12)
    require(ref asm, "41 54")     // push r12
    asm.pop(R12)
    require(ref asm, "41 5C")     // pop r12
    asm.ret()
    require(ref asm, "C3")     // ret
    asm.callOperand(regOperand(R10))
    require(ref asm, "41 FF D2")     // call r10
    asm.callOperand(memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "FF 54 24 08")     // call qword ptr [rsp+8]
    asm.jumpOperand(regOperand(Rax))
    require(ref asm, "FF E0")     // jmp rax
}

// Floats, with the forms that forget the high half of the register.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.scalar(true, 0x58, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 73 58 C9")     // vaddsd xmm1,xmm1,xmm9
    asm.scalar(true, 0x58, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1B 58 64 D5 FC")     // vaddsd xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(true, 0x59, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 73 59 C9")     // vmulsd xmm1,xmm1,xmm9
    asm.scalar(true, 0x59, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1B 59 64 D5 FC")     // vmulsd xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(true, 0x5C, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 73 5C C9")     // vsubsd xmm1,xmm1,xmm9
    asm.scalar(true, 0x5C, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1B 5C 64 D5 FC")     // vsubsd xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(true, 0x5E, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 73 5E C9")     // vdivsd xmm1,xmm1,xmm9
    asm.scalar(true, 0x5E, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1B 5E 64 D5 FC")     // vdivsd xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(true, 0x51, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 73 51 C9")     // vsqrtsd xmm1,xmm1,xmm9
    asm.scalar(true, 0x51, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1B 51 64 D5 FC")     // vsqrtsd xmm12,xmm12,[r13+rdx*8-4]
    asm.movFloat(true, Xmm0 + 8, regOperand(Xmm0 + 3))
    require(ref asm, "C5 78 28 C3")     // vmovaps xmm8,xmm3
    asm.movFloat(true, Xmm0 + 2, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "C5 FB 10 54 24 08")     // vmovsd xmm2,[rsp+8]
    asm.storeFloat(true, Mem{base: R13, index: Rdx, scale: 3, disp: -4}, Xmm0 + 10)
    require(ref asm, "C4 41 7B 11 54 D5 FC")     // vmovsd [r13+rdx*8-4],xmm10
    asm.ucomis(true, Xmm0 + 7, regOperand(Xmm0 + 8))
    require(ref asm, "C4 C1 79 2E F8")     // vucomisd xmm7,xmm8
    asm.ucomis(true, Xmm0, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "C5 F9 2E 44 24 08")     // vucomisd xmm0,[rsp+8]
    asm.scalar(false, 0x58, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 72 58 C9")     // vaddss xmm1,xmm1,xmm9
    asm.scalar(false, 0x58, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1A 58 64 D5 FC")     // vaddss xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(false, 0x59, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 72 59 C9")     // vmulss xmm1,xmm1,xmm9
    asm.scalar(false, 0x59, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1A 59 64 D5 FC")     // vmulss xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(false, 0x5C, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 72 5C C9")     // vsubss xmm1,xmm1,xmm9
    asm.scalar(false, 0x5C, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1A 5C 64 D5 FC")     // vsubss xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(false, 0x5E, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 72 5E C9")     // vdivss xmm1,xmm1,xmm9
    asm.scalar(false, 0x5E, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1A 5E 64 D5 FC")     // vdivss xmm12,xmm12,[r13+rdx*8-4]
    asm.scalar(false, 0x51, Xmm0 + 1, Xmm0 + 1, regOperand(Xmm0 + 9))
    require(ref asm, "C4 C1 72 51 C9")     // vsqrtss xmm1,xmm1,xmm9
    asm.scalar(false, 0x51, Xmm0 + 12, Xmm0 + 12, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 1A 51 64 D5 FC")     // vsqrtss xmm12,xmm12,[r13+rdx*8-4]
    asm.movFloat(false, Xmm0 + 8, regOperand(Xmm0 + 3))
    require(ref asm, "C5 78 28 C3")     // vmovaps xmm8,xmm3
    asm.movFloat(false, Xmm0 + 2, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "C5 FA 10 54 24 08")     // vmovss xmm2,[rsp+8]
    asm.storeFloat(false, Mem{base: R13, index: Rdx, scale: 3, disp: -4}, Xmm0 + 10)
    require(ref asm, "C4 41 7A 11 54 D5 FC")     // vmovss [r13+rdx*8-4],xmm10
    asm.ucomis(false, Xmm0 + 7, regOperand(Xmm0 + 8))
    require(ref asm, "C4 C1 78 2E F8")     // vucomiss xmm7,xmm8
    asm.ucomis(false, Xmm0, memOperand(Mem{base: Rsp, disp: 8}))
    require(ref asm, "C5 F8 2E 44 24 08")     // vucomiss xmm0,[rsp+8]
    asm.clearFloat(Xmm0 + 11)
    require(ref asm, "C4 41 20 57 DB")     // vxorps xmm11,xmm11,xmm11
    asm.movToFloat(true, Xmm0 + 5, regOperand(R8))
    require(ref asm, "C4 C1 F9 6E E8")     // vmovq xmm5,r8
    asm.movToFloat(false, Xmm0 + 13, regOperand(Rax))
    require(ref asm, "C5 79 6E E8")     // vmovd xmm13,eax
    asm.movFromFloat(true, regOperand(R12), Xmm0 + 1)
    require(ref asm, "C4 C1 F9 7E CC")     // vmovq r12,xmm1
    asm.movFromFloat(false, regOperand(Rdi), Xmm0 + 15)
    require(ref asm, "C5 79 7E FF")     // vmovd edi,xmm15
    asm.loadVector(Xmm0 + 4, Mem{base: Rsp, disp: 8})
    require(ref asm, "C5 F8 10 64 24 08")     // vmovups xmm4,[rsp+8]
    asm.storeVector(Mem{base: R13, index: Rdx, scale: 3, disp: -4}, Xmm0 + 9)
    require(ref asm, "C4 41 78 11 4C D5 FC")     // vmovups [r13+rdx*8-4],xmm9
    asm.toFloat(true, true, Xmm0 + 9, regOperand(R10))
    require(ref asm, "C4 41 B3 2A CA")     // vcvtsi2sd xmm9,xmm9,r10
    asm.toFloat(true, false, Xmm0 + 2, regOperand(Rax))
    require(ref asm, "C5 EB 2A D0")     // vcvtsi2sd xmm2,xmm2,eax
    asm.toFloat(false, true, Xmm0 + 2, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 C1 EA 2A 54 D5 FC")     // vcvtsi2ss xmm2,xmm2,qword ptr [r13+rdx*8-4]
    asm.toFloat(false, false, Xmm0 + 9, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 41 32 2A 4C D5 FC")     // vcvtsi2ss xmm9,xmm9,dword ptr [r13+rdx*8-4]
    asm.toInteger(true, true, R10, regOperand(Xmm0 + 9))
    require(ref asm, "C4 41 FB 2C D1")     // vcvttsd2si r10,xmm9
    asm.toInteger(true, false, Rax, memOperand(Mem{base: R13, index: Rdx, scale: 3, disp: -4}))
    require(ref asm, "C4 C1 7B 2C 44 D5 FC")     // vcvttsd2si eax,[r13+rdx*8-4]
    asm.toInteger(false, true, Rdi, regOperand(Xmm0 + 3))
    require(ref asm, "C4 E1 FA 2C FB")     // vcvttss2si rdi,xmm3
    asm.toInteger(false, false, R12, regOperand(Xmm0 + 3))
    require(ref asm, "C5 7A 2C E3")     // vcvttss2si r12d,xmm3
}

// In a program that cannot move, the module data has an address, which can go with an index.
#test
{
    using X64
    var asm: Assembler
    asm.clear()
    asm.isFixed = true
    asm.lea(true, Rdx, Mem{fix: .Data, disp: 64})
    require(ref asm, "BA 40 00 00 00")     // mov edx,64
    asm.lea(true, R9, Mem{fix: .Data, disp: 64})
    require(ref asm, "41 B9 40 00 00 00")     // mov r9d,64
    asm.lea(true, Rdx, Mem{fix: .Data, index: Rcx, scale: 3, disp: 64})
    require(ref asm, "48 8D 14 CD 40 00 00 00")     // lea rdx,[rcx*8+64]
    asm.rm(0, 0x8B, 0x48, R9, Mem{fix: .Data, index: R13, scale: 2, disp: -8})
    require(ref asm, "4E 8B 0C AD F8 FF FF FF")     // mov r9,[r13*4-8]
    asm.rm(0, 0x8B, 0, Rdx, Mem{fix: .Data, index: R12, scale: 0})
    require(ref asm, "42 8B 14 25 00 00 00 00")     // mov edx,[r12*1]
    asm.rm(0, 0x8B, 0, Rdx, Mem{fix: .Data, base: Rcx, disp: 64})
    require(ref asm, "8B 91 40 00 00 00")     // mov edx,[rcx+64]
    asm.rm(0, 0x8B, 0x48, R9, Mem{fix: .Data, base: R12, disp: 64})
    require(ref asm, "4D 8B 8C 24 40 00 00 00")     // mov r9,[r12+64]
    asm.rm(0, 0x8B, 0, Rdx, Mem{fix: .Data, base: R13})
    require(ref asm, "41 8B 95 00 00 00 00")     // mov edx,[r13+0]
    asm.lea(true, Rdx, Mem{fix: .Data, base: Rbp, disp: 64})
    require(ref asm, "48 8D 95 40 00 00 00")     // lea rdx,[rbp+64]
    asm.loadZero(2, R10, Mem{fix: .FixedCode, index: R10, scale: 2})
    require(ref asm, "46 8B 14 95 00 00 00 00")     // mov r10d,[r10*4]
}
