#global #[Swag.StrictSafety, Swag.NeverLocks]
#global if #os == Swag.TargetOs.Linux
#global export

const BPF_LD  = 0x00_u16
const BPF_W   = 0x00_u16
const BPF_ABS = 0x20_u16
const BPF_JMP = 0x05_u16
const BPF_JEQ = 0x10_u16
const BPF_K   = 0x00_u16
const BPF_RET = 0x06_u16

struct sock_filter
{
    public
    {
        code: u16
        jt:   u8
        jf:   u8
        k:    u32
    }
}

struct sock_fprog
{
    public
    {
        len: u16
        #[Swag.View]
        filter: [*] sock_filter
    }
}

#assert(#sizeof(sock_filter) == 8)
#assert(#sizeof(sock_fprog) == 16)
#assert(#offsetof(sock_fprog.filter) == 8)
