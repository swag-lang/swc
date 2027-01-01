#global private
#global #[Swag.StrictSafety]

/**
# Raw Memory

'Swag.memcpy' copies non-overlapping bytes, 'Swag.memmove' supports overlap, 'Swag.memset'
writes one byte value repeatedly, and 'Swag.memcmp' compares byte sequences. Counts
are expressed in bytes. All block pointers must be non-null, including when the count is zero.
*/
#test
{
    var source      = [1_u8, 2, 3, 4]
    var destination = [0_u8, 0, 0, 0]

    #[Swag.Trusted("Every byte range stays within its four-element array, and memcpy reads from a distinct array")]
    {
        Swag.memcpy(ref destination[0], ref source[0], source.count)
        Swag.require(Swag.memcmp(ref destination[0], ref source[0], source.count) == 0)

        Swag.memmove(ref destination[1], ref destination[0], 3)
        Swag.require(destination[0] == 1 and destination[1] == 1)
        Swag.require(destination[2] == 2 and destination[3] == 3)

        Swag.memset(ref destination[0], 0_u8, destination.count)
        Swag.require(destination[0] == 0 and destination[1] == 0)
        Swag.require(destination[2] == 0 and destination[3] == 0)
    }
}

/**
# Atomic Read-Modify-Write

Atomic intrinsics update an integer through a pointer and return its **previous**
value. The family includes add, bitwise and/or/xor, exchange, and compare-
exchange.
*/
#test
{
    var counter = 10_s32

    let beforeAdd = Swag.atomicAdd(ref counter, 5)
    Swag.require(beforeAdd == 10 and counter == 15)

    let beforeExchange = Swag.atomicExchange(ref counter, 20)
    Swag.require(beforeExchange == 15 and counter == 20)

    let beforeCompareExchange = Swag.atomicCompareExchange(ref counter, 20, 30)
    Swag.require(beforeCompareExchange == 20 and counter == 30)
}

/**
# Atomic Read

'Swag.atomicLoad' reads an integer through a pointer as one atomic access. It is a plain
load on x86-64, so it takes no bus lock, and the compiler never hoists, merges, or drops
it: a loop polling a value that another thread publishes reads memory on every iteration.
*/
#test
{
    var flag = 0_u32
    Swag.require(Swag.atomicLoad(ref flag) == 0)

    discard Swag.atomicExchange(ref flag, 1)
    Swag.require(Swag.atomicLoad(ref flag) == 1)
}

/**
# Atomic Write

'Swag.atomicStore' writes an integer through a pointer as one atomic access, and returns
nothing. It is a plain store on x86-64, where 'Swag.atomicExchange' takes a bus lock, and the
compiler never drops it, merges it, or moves another access across it. What a thread wrote
before it is visible to a thread whose 'Swag.atomicLoad' reads the value. The memory model
states what that write does not order.
*/
#test
{
    var flag = 0_u32
    Swag.atomicStore(ref flag, 1)
    Swag.require(Swag.atomicLoad(ref flag) == 1)
}

/**
# Prefetch

'Swag.prefetch' tells the processor that the bytes at an address will be read soon, so
it can start bringing their cache line in while other work proceeds. It is a hint and
nothing more: it never faults, returns nothing, and changes no value the program can
observe. The address may be null, dangling, or one past the end of a buffer, and a target
without a prefetch instruction simply ignores the call. On x86-64 it is 'prefetcht0'.

A prefetch pays when it is issued well before the read, typically for the next item of
a loop whose address is known early, such as the reference rows a video decoder will
interpolate for the next block.
*/
#test
{
    const Width = 64
    var pixels: [4 * Width] u8
    var sum = 0_u32
    for row in 0 until 4
    {
        // Ask for the next row while this one is summed. The last hint points one past
        // the end of 'pixels', which is harmless.
        Swag.prefetch(pixels.buffer + (row + 1) * Width)
        for col in 0 until Width
        {
            sum += pixels[row * Width + col]
        }
    }

    Swag.require(sum == 0)
    Swag.prefetch(null)
}

/**
> WARNING:
> Raw memory operations bypass 'opPostCopy', 'opPostMove', and 'opDrop'. Do not
> use them to copy or relocate lifecycle-bearing values unless the type's
> invariants explicitly permit it.
*/
