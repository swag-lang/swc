#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux and #arch == Swag.TargetArch.X86_64
#global export

// io_uring_setup(2) flags.
const IORING_SETUP_IOPOLL        = 1_u32 << 0
const IORING_SETUP_SQPOLL        = 1_u32 << 1
const IORING_SETUP_SQ_AFF        = 1_u32 << 2
const IORING_SETUP_CQSIZE        = 1_u32 << 3
const IORING_SETUP_CLAMP         = 1_u32 << 4
const IORING_SETUP_ATTACH_WQ     = 1_u32 << 5
const IORING_SETUP_R_DISABLED    = 1_u32 << 6
const IORING_SETUP_SUBMIT_ALL    = 1_u32 << 7
const IORING_SETUP_COOP_TASKRUN  = 1_u32 << 8
const IORING_SETUP_SINGLE_ISSUER = 1_u32 << 12

// Features reported in io_uring_params.features.
const IORING_FEAT_SINGLE_MMAP     = 1_u32 << 0
const IORING_FEAT_NODROP          = 1_u32 << 1
const IORING_FEAT_SUBMIT_STABLE   = 1_u32 << 2
const IORING_FEAT_RW_CUR_POS      = 1_u32 << 3
const IORING_FEAT_CUR_PERSONALITY = 1_u32 << 4
const IORING_FEAT_FAST_POLL       = 1_u32 << 5

// Offsets of the mappings of a ring descriptor.
const IORING_OFF_SQ_RING = 0_s64
const IORING_OFF_CQ_RING = 0x8000000_s64
const IORING_OFF_SQES    = 0x10000000_s64

// io_uring_enter(2) flags.
const IORING_ENTER_GETEVENTS = 1_u32 << 0
const IORING_ENTER_SQ_WAKEUP = 1_u32 << 1
const IORING_ENTER_SQ_WAIT   = 1_u32 << 2

// Submission queue ring flags.
const IORING_SQ_NEED_WAKEUP = 1_u32 << 0
const IORING_SQ_CQ_OVERFLOW = 1_u32 << 1

// Submission entry flags.
const IOSQE_FIXED_FILE    = 1_u8 << 0
const IOSQE_IO_DRAIN      = 1_u8 << 1
const IOSQE_IO_LINK       = 1_u8 << 2
const IOSQE_IO_HARDLINK   = 1_u8 << 3
const IOSQE_ASYNC         = 1_u8 << 4
const IOSQE_BUFFER_SELECT = 1_u8 << 5

// Operation codes.
const IORING_OP_NOP          = 0_u8
const IORING_OP_READV        = 1_u8
const IORING_OP_WRITEV       = 2_u8
const IORING_OP_FSYNC        = 3_u8
const IORING_OP_READ_FIXED   = 4_u8
const IORING_OP_WRITE_FIXED  = 5_u8
const IORING_OP_POLL_ADD     = 6_u8
const IORING_OP_POLL_REMOVE  = 7_u8
const IORING_OP_ASYNC_CANCEL = 14_u8
const IORING_OP_OPENAT       = 18_u8
const IORING_OP_CLOSE        = 19_u8
const IORING_OP_STATX        = 21_u8
const IORING_OP_READ         = 22_u8
const IORING_OP_WRITE        = 23_u8

struct io_sqring_offsets
{
    public
    {
        head:         u32
        tail:         u32
        ring_mask:    u32
        ring_entries: u32
        flags:        u32
        dropped:      u32
        array:        u32
        resv1:        u32
        user_addr:    u64
    }
}

struct io_cqring_offsets
{
    public
    {
        head:         u32
        tail:         u32
        ring_mask:    u32
        ring_entries: u32
        overflow:     u32
        cqes:         u32
        flags:        u32
        resv1:        u32
        user_addr:    u64
    }
}

struct io_uring_params
{
    public
    {
        sq_entries:     u32
        cq_entries:     u32
        flags:          u32
        sq_thread_cpu:  u32
        sq_thread_idle: u32
        features:       u32
        wq_fd:          u32
        resv:           [3] u32
        sq_off:         io_sqring_offsets
        cq_off:         io_cqring_offsets
    }
}

// The unions of the kernel header are flattened to their first member: `off` is also `addr2`,
// `addr` also `splice_off_in`, `rw_flags` every per-operation flag word, `buf_index` also
// `buf_group`, and `splice_fd_in` also `file_index`.
struct io_uring_sqe
{
    public
    {
        opcode:       u8
        flags:        u8
        ioprio:       u16
        fd:           s32
        off:          u64
        addr:         u64
        len:          u32
        rw_flags:     u32
        user_data:    u64
        buf_index:    u16
        personality:  u16
        splice_fd_in: s32
        addr3:        u64
        pad2:         [1] u64     // `__pad2` in the kernel header.
    }
}

struct io_uring_cqe
{
    public
    {
        user_data: u64
        res:       s32
        flags:     u32
    }
}

#assert(#sizeof(io_sqring_offsets) == 40)
#assert(#sizeof(io_cqring_offsets) == 40)
#assert(#sizeof(io_uring_params) == 120)
#assert(#offsetof(io_uring_params.sq_off) == 40)
#assert(#sizeof(io_uring_sqe) == 64)
#assert(#offsetof(io_uring_sqe.user_data) == 32)
#assert(#offsetof(io_uring_sqe.addr3) == 48)
#assert(#sizeof(io_uring_cqe) == 16)

// glibc has no wrapper for these system calls: they go through syscall(2) and return -1 with
// errno set on failure.

// Creates a ring of at least `entries` submission entries and returns its descriptor.
#[Swag.Trusted("The kernel reads and writes the parameters only, which this address has")]
func io_uring_setup(entries: u32, params: *io_uring_params)->s32
{
    return cast(s32, syscall(SYS_io_uring_setup, entries, params))
}

// Submits `to_submit` entries and waits for `min_complete` completions with IORING_ENTER_GETEVENTS.
#[Swag.NeedsTrust("the kernel writes where the submitted entries say, and reads sigsz bytes at sig"),
  Swag.Trusted("The caller answers for the entries of the ring and for the signal set")]
func io_uring_enter(fd: s32, to_submit: u32, min_complete: u32, flags: u32, sig: maybe [*] const void, sigsz: u64)->s32
{
    return cast(s32, syscall(SYS_io_uring_enter, fd, to_submit, min_complete, flags, sig, sigsz))
}

// Registers or unregisters resources of a ring.
#[Swag.NeedsTrust("the kernel reads nr_args entries at arg, and can keep the addresses that they have"),
  Swag.Trusted("The caller answers for the entries and for the memory that they name")]
func io_uring_register(fd: s32, opcode: u32, arg: maybe [*] void, nr_args: u32)->s32
{
    return cast(s32, syscall(SYS_io_uring_register, fd, opcode, arg, nr_args))
}
