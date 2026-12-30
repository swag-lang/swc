#global #[Swag.StrictSafety, Swag.NeverLocks]

// Checks a programmer invariant and stops execution when it is false.
//
// Assertions are controlled by [[Swag.SafetyWhat.Assert]] in [[Swag.Build.Config.safetyGuards]]
// and by [[Swag.Safety]] overrides. The devmode and release-safe presets enable them by default.
// Ordinary 'swc test' enables them in every preset. 'swc test --delivery' follows the build's
// assertion policy, so release leaves them off by default. Local [[Swag.Safety]] overrides apply in all modes.
// Disabled assertions emit no code and evaluate none of their arguments; their arguments
// still need to type-check. Keep required side effects outside assertions.
// The optional message and source location are evaluated only when the condition is false.
// The condition establishes flow-narrowing facts for subsequent code even when disabled:
// callers remain responsible for the invariant. Use '#assert' for unconditional compile-time checks.
func assert(value: bool, message: maybe string = null, loc = #callerlocation)

// Fails the running test and stops it when `value` is false.
//
// A test verdict, not a programmer invariant: no [[Swag.Safety]] setting or configuration removes
// it, so a test proves the same thing in every build. The condition is always evaluated. Without
// `message`, the report shows the condition's source. Like [[Swag.assert]], the condition narrows
// the code that follows. Outside a test, a failed requirement stops the program.
func require(value: bool, message: maybe string = null, loc = #callerlocation)

// Records a failure of the running test when `value` is false, and lets the test go on.
//
// The test runs to its end, reports every failed check, and is then counted as failed. Use it for
// an observation that leaves the program's state intact, such as comparing a result with its
// reference; use [[Swag.require]] when the rest of the test depends on the condition. The
// condition is always evaluated and never narrows the code that follows. Without `message`, the
// report shows the condition's source. Outside a test, a failed check stops the program.
func check(value: bool, message: maybe string = null, loc = #callerlocation)

// Stops execution in the attached debugger, as a breakpoint instruction.
func breakpoint()

// Returns the context of the current thread.
func getContext()->*Swag.Context

// Makes `context` the context of the current thread.
func setContext(context: *const Swag.Context)

// Returns the description of the current process.
func processInfo()->*Swag.ProcessInfo

// Returns every loaded module.
func modules()->maybe [..] const Swag.Module

// Returns an [[ICompiler]] interface to communicate with the compiler.
func compiler()->Swag.ICompiler

// Sets the `size` bytes at `dst` to `value`.
//
// `dst` must be non-null, including when `size` is zero.
func memset(dst: [*] void, value: u8, size: u64)

// Copies `size` bytes from `src` to `dst`; the two blocks must not overlap.
//
// Both pointers must be non-null, including when `size` is zero.
func memcpy(dst: [*] void, src: [*] const void, size: u64)

// Copies `size` bytes from `src` to `dst`, which may overlap.
//
// Both pointers must be non-null, including when `size` is zero.
func memmove(dst: [*] void, src: [*] const void, size: u64)

// Compares `size` bytes and returns a negative value, zero, or a positive value.
//
// The sign gives the lexicographic order of the first differing unsigned bytes.
// A zero `size` compares equal; both pointers must still be non-null.
#[Swag.ReadOnly]
func memcmp(dst, src: [*] const void, size: u64)->s32

// Hints that the bytes at `addr` will be read soon, so the processor can start moving their cache line closer.
//
// It never faults and changes nothing the program can observe: `addr` may be null, dangling, or one past the
// end of a buffer, and a target without a prefetch instruction treats the call as a no-op.
func prefetch(addr: maybe [*] const void)

// Atomic read-modify-write operations. Each one returns the value `addr` held before it.
#[Swag.Discardable]
{
    // Adds `value` to the integer at `addr`, atomically.
    func atomicAdd(addr: *s8, value: s8)->s8
    func atomicAdd(addr: *s16, value: s16)->s16
    func atomicAdd(addr: *s32, value: s32)->s32
    func atomicAdd(addr: *s64, value: s64)->s64
    func atomicAdd(addr: *u8, value: u8)->u8
    func atomicAdd(addr: *u16, value: u16)->u16
    func atomicAdd(addr: *u32, value: u32)->u32
    func atomicAdd(addr: *u64, value: u64)->u64

    // Combines `value` into the integer at `addr` with a bitwise and, atomically.
    func atomicAnd(addr: *s8, value: s8)->s8
    func atomicAnd(addr: *s16, value: s16)->s16
    func atomicAnd(addr: *s32, value: s32)->s32
    func atomicAnd(addr: *s64, value: s64)->s64
    func atomicAnd(addr: *u8, value: u8)->u8
    func atomicAnd(addr: *u16, value: u16)->u16
    func atomicAnd(addr: *u32, value: u32)->u32
    func atomicAnd(addr: *u64, value: u64)->u64

    // Combines `value` into the integer at `addr` with a bitwise or, atomically.
    func atomicOr(addr: *s8, value: s8)->s8
    func atomicOr(addr: *s16, value: s16)->s16
    func atomicOr(addr: *s32, value: s32)->s32
    func atomicOr(addr: *s64, value: s64)->s64
    func atomicOr(addr: *u8, value: u8)->u8
    func atomicOr(addr: *u16, value: u16)->u16
    func atomicOr(addr: *u32, value: u32)->u32
    func atomicOr(addr: *u64, value: u64)->u64

    // Combines `value` into the integer at `addr` with a bitwise xor, atomically.
    func atomicXor(addr: *s8, value: s8)->s8
    func atomicXor(addr: *s16, value: s16)->s16
    func atomicXor(addr: *s32, value: s32)->s32
    func atomicXor(addr: *s64, value: s64)->s64
    func atomicXor(addr: *u8, value: u8)->u8
    func atomicXor(addr: *u16, value: u16)->u16
    func atomicXor(addr: *u32, value: u32)->u32
    func atomicXor(addr: *u64, value: u64)->u64

    // Stores `exchangeWith` at `addr`, atomically.
    func atomicExchange(addr: *s8, exchangeWith: s8)->s8
    func atomicExchange(addr: *s16, exchangeWith: s16)->s16
    func atomicExchange(addr: *s32, exchangeWith: s32)->s32
    func atomicExchange(addr: *s64, exchangeWith: s64)->s64
    func atomicExchange(addr: *u8, exchangeWith: u8)->u8
    func atomicExchange(addr: *u16, exchangeWith: u16)->u16
    func atomicExchange(addr: *u32, exchangeWith: u32)->u32
    func atomicExchange(addr: *u64, exchangeWith: u64)->u64

    // Stores `exchangeWith` at `addr` when it holds `compareTo`, atomically.
    func atomicCompareExchange(addr: *s8, compareTo, exchangeWith: s8)->s8
    func atomicCompareExchange(addr: *s16, compareTo, exchangeWith: s16)->s16
    func atomicCompareExchange(addr: *s32, compareTo, exchangeWith: s32)->s32
    func atomicCompareExchange(addr: *s64, compareTo, exchangeWith: s64)->s64
    func atomicCompareExchange(addr: *u8, compareTo, exchangeWith: u8)->u8
    func atomicCompareExchange(addr: *u16, compareTo, exchangeWith: u16)->u16
    func atomicCompareExchange(addr: *u32, compareTo, exchangeWith: u32)->u32
    func atomicCompareExchange(addr: *u64, compareTo, exchangeWith: u64)->u64
}

// Reads the value at `addr` as one atomic access.
//
// It is a plain load on x86-64, so it takes no bus lock, and the compiler never hoists,
// merges, or drops it: a loop polling a value another thread publishes reads memory on
// every iteration.
func atomicLoad(addr: *s8)->s8
func atomicLoad(addr: *s16)->s16
func atomicLoad(addr: *s32)->s32
func atomicLoad(addr: *s64)->s64
func atomicLoad(addr: *u8)->u8
func atomicLoad(addr: *u16)->u16
func atomicLoad(addr: *u32)->u32
func atomicLoad(addr: *u64)->u64

// Writes `value` at `addr` as one atomic access.
//
// It is a plain store on x86-64, so it takes no bus lock where [[Swag.atomicExchange]] does, and the
// compiler never drops, merges, or moves another access across it: everything written before it
// is visible to a thread that reads the value with [[Swag.atomicLoad]].
func atomicStore(addr: *s8, value: s8)
func atomicStore(addr: *s16, value: s16)
func atomicStore(addr: *s32, value: s32)
func atomicStore(addr: *s64, value: s64)
func atomicStore(addr: *u8, value: u8)
func atomicStore(addr: *u16, value: u16)
func atomicStore(addr: *u32, value: u32)
func atomicStore(addr: *u64, value: u64)

// Intrinsics also evaluated at compile time.
#[Swag.ConstExpr]
{
    // Returns the square root of `value`.
    func sqrt(value: f32)->f32
    func sqrt(value: f64)->f64

    // Returns the smaller of two values.
    func min(value1, value2: s8)->s8
    func min(value1, value2: s16)->s16
    func min(value1, value2: s32)->s32
    func min(value1, value2: s64)->s64
    func min(value1, value2: u8)->u8
    func min(value1, value2: u16)->u16
    func min(value1, value2: u32)->u32
    func min(value1, value2: u64)->u64
    func min(value1, value2: f32)->f32
    func min(value1, value2: f64)->f64

    // Returns the larger of two values.
    func max(value1, value2: s8)->s8
    func max(value1, value2: s16)->s16
    func max(value1, value2: s32)->s32
    func max(value1, value2: s64)->s64
    func max(value1, value2: u8)->u8
    func max(value1, value2: u16)->u16
    func max(value1, value2: u32)->u32
    func max(value1, value2: u64)->u64
    func max(value1, value2: f32)->f32
    func max(value1, value2: f64)->f64

    // Returns the absolute value of `value`.
    func abs(value: s8)->s8
    func abs(value: s16)->s16
    func abs(value: s32)->s32
    func abs(value: s64)->s64
    func abs(value: f32)->f32
    func abs(value: f64)->f64

    // Rotates the bits of `value` left by `num` positions.
    func rol(value: u8, num: u8)->u8
    func rol(value: u16, num: u8)->u16
    func rol(value: u32, num: u8)->u32
    func rol(value: u64, num: u8)->u64

    // Rotates the bits of `value` right by `num` positions.
    func ror(value: u8, num: u8)->u8
    func ror(value: u16, num: u8)->u16
    func ror(value: u32, num: u8)->u32
    func ror(value: u64, num: u8)->u64

    // Reverses the order of bytes in an integer.
    func byteSwap(value: u16)->u16
    func byteSwap(value: u32)->u32
    func byteSwap(value: u64)->u64

    // Returns the low 64 bits of the unsigned product and writes the high 64 bits to `high`.
    func mulWide(left, right: u64, high: *u64)->u64

    // Returns the low half of the product plus both addends and writes the high half to `high`.
    func mulWide(left, right, first, second: u64, high: *u64)->u64

    // Returns the number of bits set to 1.
    func countOnes(value: u8)->u8
    func countOnes(value: u16)->u16
    func countOnes(value: u32)->u32
    func countOnes(value: u64)->u64

    // Returns the number of zero bits below the lowest set bit, or the operand width when `value` is zero.
    func trailingZeros(value: u8)->u8
    func trailingZeros(value: u16)->u16
    func trailingZeros(value: u32)->u32
    func trailingZeros(value: u64)->u64

    // Returns the number of zero bits above the highest set bit, or the operand width when `value` is zero.
    func leadingZeros(value: u8)->u8
    func leadingZeros(value: u16)->u16
    func leadingZeros(value: u32)->u32
    func leadingZeros(value: u64)->u64

    // Returns '(val1 * val2) + val3'.
    //
    // The product rounds to the result type before the addition, even when the build
    // enables floating-point contraction.
    func mulAdd(val1, val2, val3: f32)->f32
    func mulAdd(val1, val2, val3: f64)->f64

    // Returns '(val1 * val2) + val3', rounded once.
    //
    // The product is exact, whatever the build configuration. `fusedMulAdd(a, b, -(a * b))` is the rounding
    // error of `a * b`.
    func fusedMulAdd(val1, val2, val3: f32)->f32
    func fusedMulAdd(val1, val2, val3: f64)->f64

    // Rounds toward minus infinity.
    func floor(value: f32)->f32
    func floor(value: f64)->f64

    // Rounds toward plus infinity.
    func ceil(value: f32)->f32
    func ceil(value: f64)->f64

    // Rounds toward zero.
    func trunc(value: f32)->f32
    func trunc(value: f64)->f64

    // Rounds to the nearest integer, halfway cases away from zero.
    func round(value: f32)->f32
    func round(value: f64)->f64
}

// Packed vector intrinsics. Every operation maps to one hardware form of the
// baseline instruction set; none folds into a compile-time constant, but all
// of them execute under compile-time evaluation like any other code.
{
    // Element-wise minimum and maximum.
    func min(value1, value2: #simd [16] u8)->#simd [16] u8
    func min(value1, value2: #simd [32] u8)->#simd [32] u8
    func min(value1, value2: #simd [16] s8)->#simd [16] s8
    func min(value1, value2: #simd [32] s8)->#simd [32] s8
    func min(value1, value2: #simd [8] u16)->#simd [8] u16
    func min(value1, value2: #simd [16] u16)->#simd [16] u16
    func min(value1, value2: #simd [8] s16)->#simd [8] s16
    func min(value1, value2: #simd [16] s16)->#simd [16] s16
    func min(value1, value2: #simd [4] u32)->#simd [4] u32
    func min(value1, value2: #simd [8] u32)->#simd [8] u32
    func min(value1, value2: #simd [4] s32)->#simd [4] s32
    func min(value1, value2: #simd [8] s32)->#simd [8] s32
    func min(value1, value2: #simd [2] u64)->#simd [2] u64
    func min(value1, value2: #simd [4] u64)->#simd [4] u64
    func min(value1, value2: #simd [2] s64)->#simd [2] s64
    func min(value1, value2: #simd [4] s64)->#simd [4] s64
    func min(value1, value2: #simd [4] f32)->#simd [4] f32
    func min(value1, value2: #simd [8] f32)->#simd [8] f32
    func min(value1, value2: #simd [2] f64)->#simd [2] f64
    func min(value1, value2: #simd [4] f64)->#simd [4] f64
    func max(value1, value2: #simd [16] u8)->#simd [16] u8
    func max(value1, value2: #simd [32] u8)->#simd [32] u8
    func max(value1, value2: #simd [16] s8)->#simd [16] s8
    func max(value1, value2: #simd [32] s8)->#simd [32] s8
    func max(value1, value2: #simd [8] u16)->#simd [8] u16
    func max(value1, value2: #simd [16] u16)->#simd [16] u16
    func max(value1, value2: #simd [8] s16)->#simd [8] s16
    func max(value1, value2: #simd [16] s16)->#simd [16] s16
    func max(value1, value2: #simd [4] u32)->#simd [4] u32
    func max(value1, value2: #simd [8] u32)->#simd [8] u32
    func max(value1, value2: #simd [4] s32)->#simd [4] s32
    func max(value1, value2: #simd [8] s32)->#simd [8] s32
    func max(value1, value2: #simd [2] u64)->#simd [2] u64
    func max(value1, value2: #simd [4] u64)->#simd [4] u64
    func max(value1, value2: #simd [2] s64)->#simd [2] s64
    func max(value1, value2: #simd [4] s64)->#simd [4] s64
    func max(value1, value2: #simd [4] f32)->#simd [4] f32
    func max(value1, value2: #simd [8] f32)->#simd [8] f32
    func max(value1, value2: #simd [2] f64)->#simd [2] f64
    func max(value1, value2: #simd [4] f64)->#simd [4] f64

    // Element-wise absolute value and square root. A float lane clears its sign
    // bit, so a NaN stays that NaN and a negative zero becomes a positive one.
    func abs(value: #simd [16] s8)->#simd [16] s8
    func abs(value: #simd [32] s8)->#simd [32] s8
    func abs(value: #simd [8] s16)->#simd [8] s16
    func abs(value: #simd [16] s16)->#simd [16] s16
    func abs(value: #simd [4] s32)->#simd [4] s32
    func abs(value: #simd [8] s32)->#simd [8] s32
    func abs(value: #simd [2] s64)->#simd [2] s64
    func abs(value: #simd [4] s64)->#simd [4] s64
    func abs(value: #simd [4] f32)->#simd [4] f32
    func abs(value: #simd [8] f32)->#simd [8] f32
    func abs(value: #simd [2] f64)->#simd [2] f64
    func abs(value: #simd [4] f64)->#simd [4] f64
    func sqrt(value: #simd [4] f32)->#simd [4] f32
    func sqrt(value: #simd [8] f32)->#simd [8] f32
    func sqrt(value: #simd [2] f64)->#simd [2] f64
    func sqrt(value: #simd [4] f64)->#simd [4] f64

    // Element-wise bit rotation. Every lane rotates by 'num' taken modulo the
    // lane width, exactly like the scalar forms.
    func rol(value: #simd [16] u8, num: u8)->#simd [16] u8
    func rol(value: #simd [32] u8, num: u8)->#simd [32] u8
    func rol(value: #simd [8] u16, num: u8)->#simd [8] u16
    func rol(value: #simd [16] u16, num: u8)->#simd [16] u16
    func rol(value: #simd [4] u32, num: u8)->#simd [4] u32
    func rol(value: #simd [8] u32, num: u8)->#simd [8] u32
    func rol(value: #simd [2] u64, num: u8)->#simd [2] u64
    func rol(value: #simd [4] u64, num: u8)->#simd [4] u64
    func ror(value: #simd [16] u8, num: u8)->#simd [16] u8
    func ror(value: #simd [32] u8, num: u8)->#simd [32] u8
    func ror(value: #simd [8] u16, num: u8)->#simd [8] u16
    func ror(value: #simd [16] u16, num: u8)->#simd [16] u16
    func ror(value: #simd [4] u32, num: u8)->#simd [4] u32
    func ror(value: #simd [8] u32, num: u8)->#simd [8] u32
    func ror(value: #simd [2] u64, num: u8)->#simd [2] u64
    func ror(value: #simd [4] u64, num: u8)->#simd [4] u64

    // Rotates every lane right by the constant `num`, taken modulo the lane width.
    //
    // Call only when [[hasCpuFeature]] reports `.PackedRotate`. [[ror]] also
    // supports runtime counts and works without this feature.
    func vecRotateRight(value: #simd [4] u32, num: u8)->#simd [4] u32
    func vecRotateRight(value: #simd [8] u32, num: u8)->#simd [8] u32
    func vecRotateRight(value: #simd [2] u64, num: u8)->#simd [2] u64
    func vecRotateRight(value: #simd [4] u64, num: u8)->#simd [4] u64

    // Element-wise bit counts, each lane answering what the scalar form answers
    // for one value of that width.
    func countOnes(value: #simd [16] u8)->#simd [16] u8
    func countOnes(value: #simd [32] u8)->#simd [32] u8
    func countOnes(value: #simd [8] u16)->#simd [8] u16
    func countOnes(value: #simd [16] u16)->#simd [16] u16
    func countOnes(value: #simd [4] u32)->#simd [4] u32
    func countOnes(value: #simd [8] u32)->#simd [8] u32
    func countOnes(value: #simd [2] u64)->#simd [2] u64
    func countOnes(value: #simd [4] u64)->#simd [4] u64
    func trailingZeros(value: #simd [16] u8)->#simd [16] u8
    func trailingZeros(value: #simd [32] u8)->#simd [32] u8
    func trailingZeros(value: #simd [8] u16)->#simd [8] u16
    func trailingZeros(value: #simd [16] u16)->#simd [16] u16
    func trailingZeros(value: #simd [4] u32)->#simd [4] u32
    func trailingZeros(value: #simd [8] u32)->#simd [8] u32
    func trailingZeros(value: #simd [2] u64)->#simd [2] u64
    func trailingZeros(value: #simd [4] u64)->#simd [4] u64
    func leadingZeros(value: #simd [16] u8)->#simd [16] u8
    func leadingZeros(value: #simd [32] u8)->#simd [32] u8
    func leadingZeros(value: #simd [8] u16)->#simd [8] u16
    func leadingZeros(value: #simd [16] u16)->#simd [16] u16
    func leadingZeros(value: #simd [4] u32)->#simd [4] u32
    func leadingZeros(value: #simd [8] u32)->#simd [8] u32
    func leadingZeros(value: #simd [2] u64)->#simd [2] u64
    func leadingZeros(value: #simd [4] u64)->#simd [4] u64

    // Element-wise byte reversal inside every lane.
    func byteSwap(value: #simd [8] u16)->#simd [8] u16
    func byteSwap(value: #simd [16] u16)->#simd [16] u16
    func byteSwap(value: #simd [4] u32)->#simd [4] u32
    func byteSwap(value: #simd [8] u32)->#simd [8] u32
    func byteSwap(value: #simd [2] u64)->#simd [2] u64
    func byteSwap(value: #simd [4] u64)->#simd [4] u64

    // Element-wise '(val1 * val2) + val3'.
    //
    // Each lane rounds its product to the element type before the addition, even when
    // the build enables floating-point contraction.
    func mulAdd(val1, val2, val3: #simd [4] f32)->#simd [4] f32
    func mulAdd(val1, val2, val3: #simd [8] f32)->#simd [8] f32
    func mulAdd(val1, val2, val3: #simd [2] f64)->#simd [2] f64
    func mulAdd(val1, val2, val3: #simd [4] f64)->#simd [4] f64

    // Element-wise '(val1 * val2) + val3', rounded once.
    func fusedMulAdd(val1, val2, val3: #simd [4] f32)->#simd [4] f32
    func fusedMulAdd(val1, val2, val3: #simd [8] f32)->#simd [8] f32
    func fusedMulAdd(val1, val2, val3: #simd [2] f64)->#simd [2] f64
    func fusedMulAdd(val1, val2, val3: #simd [4] f64)->#simd [4] f64

    // Element-wise float rounding. There is no packed round-away-from-zero.
    func floor(value: #simd [4] f32)->#simd [4] f32
    func floor(value: #simd [8] f32)->#simd [8] f32
    func floor(value: #simd [2] f64)->#simd [2] f64
    func floor(value: #simd [4] f64)->#simd [4] f64
    func ceil(value: #simd [4] f32)->#simd [4] f32
    func ceil(value: #simd [8] f32)->#simd [8] f32
    func ceil(value: #simd [2] f64)->#simd [2] f64
    func ceil(value: #simd [4] f64)->#simd [4] f64
    func trunc(value: #simd [4] f32)->#simd [4] f32
    func trunc(value: #simd [8] f32)->#simd [8] f32
    func trunc(value: #simd [2] f64)->#simd [2] f64
    func trunc(value: #simd [4] f64)->#simd [4] f64

    // Broadcast: every lane of the result takes the value of the scalar.
    //
    // The lane type names the vector, so a 'u8' fills sixteen lanes and an 'f64' fills two.
    func vecSplat(value: u8)->#simd [16] u8
    func vecSplat(value: s8)->#simd [16] s8
    func vecSplat(value: u16)->#simd [8] u16
    func vecSplat(value: s16)->#simd [8] s16
    func vecSplat(value: u32)->#simd [4] u32
    func vecSplat(value: s32)->#simd [4] s32
    func vecSplat(value: u64)->#simd [2] u64
    func vecSplat(value: s64)->#simd [2] s64
    func vecSplat(value: f32)->#simd [4] f32
    func vecSplat(value: f64)->#simd [2] f64

    // Wide broadcast: the same fill into a 32-byte vector, twice as many lanes.
    func vecSplatWide(value: u8)->#simd [32] u8
    func vecSplatWide(value: s8)->#simd [32] s8
    func vecSplatWide(value: u16)->#simd [16] u16
    func vecSplatWide(value: s16)->#simd [16] s16
    func vecSplatWide(value: u32)->#simd [8] u32
    func vecSplatWide(value: s32)->#simd [8] s32
    func vecSplatWide(value: u64)->#simd [4] u64
    func vecSplatWide(value: s64)->#simd [4] s64
    func vecSplatWide(value: f32)->#simd [8] f32
    func vecSplatWide(value: f64)->#simd [4] f64

    // Halves: the low or high sixteen bytes of a 32-byte vector, and the 32-byte vector
    // whose low half is the first argument and whose high half is the second.
    func vecHalfLo(value: #simd [32] u8)->#simd [16] u8
    func vecHalfLo(value: #simd [32] s8)->#simd [16] s8
    func vecHalfLo(value: #simd [16] u16)->#simd [8] u16
    func vecHalfLo(value: #simd [16] s16)->#simd [8] s16
    func vecHalfLo(value: #simd [8] u32)->#simd [4] u32
    func vecHalfLo(value: #simd [8] s32)->#simd [4] s32
    func vecHalfLo(value: #simd [4] u64)->#simd [2] u64
    func vecHalfLo(value: #simd [4] s64)->#simd [2] s64
    func vecHalfLo(value: #simd [8] f32)->#simd [4] f32
    func vecHalfLo(value: #simd [4] f64)->#simd [2] f64
    func vecHalfHi(value: #simd [32] u8)->#simd [16] u8
    func vecHalfHi(value: #simd [32] s8)->#simd [16] s8
    func vecHalfHi(value: #simd [16] u16)->#simd [8] u16
    func vecHalfHi(value: #simd [16] s16)->#simd [8] s16
    func vecHalfHi(value: #simd [8] u32)->#simd [4] u32
    func vecHalfHi(value: #simd [8] s32)->#simd [4] s32
    func vecHalfHi(value: #simd [4] u64)->#simd [2] u64
    func vecHalfHi(value: #simd [4] s64)->#simd [2] s64
    func vecHalfHi(value: #simd [8] f32)->#simd [4] f32
    func vecHalfHi(value: #simd [4] f64)->#simd [2] f64
    func vecJoin(low, high: #simd [16] u8)->#simd [32] u8
    func vecJoin(low, high: #simd [16] s8)->#simd [32] s8
    func vecJoin(low, high: #simd [8] u16)->#simd [16] u16
    func vecJoin(low, high: #simd [8] s16)->#simd [16] s16
    func vecJoin(low, high: #simd [4] u32)->#simd [8] u32
    func vecJoin(low, high: #simd [4] s32)->#simd [8] s32
    func vecJoin(low, high: #simd [2] u64)->#simd [4] u64
    func vecJoin(low, high: #simd [2] s64)->#simd [4] s64
    func vecJoin(low, high: #simd [4] f32)->#simd [8] f32
    func vecJoin(low, high: #simd [2] f64)->#simd [4] f64

    // Saturating addition and subtraction: results clamp to the lane range instead of wrapping.
    func vecSatAdd(value1, value2: #simd [16] u8)->#simd [16] u8
    func vecSatAdd(value1, value2: #simd [32] u8)->#simd [32] u8
    func vecSatAdd(value1, value2: #simd [16] s8)->#simd [16] s8
    func vecSatAdd(value1, value2: #simd [32] s8)->#simd [32] s8
    func vecSatAdd(value1, value2: #simd [8] u16)->#simd [8] u16
    func vecSatAdd(value1, value2: #simd [16] u16)->#simd [16] u16
    func vecSatAdd(value1, value2: #simd [8] s16)->#simd [8] s16
    func vecSatAdd(value1, value2: #simd [16] s16)->#simd [16] s16
    func vecSatSub(value1, value2: #simd [16] u8)->#simd [16] u8
    func vecSatSub(value1, value2: #simd [32] u8)->#simd [32] u8
    func vecSatSub(value1, value2: #simd [16] s8)->#simd [16] s8
    func vecSatSub(value1, value2: #simd [32] s8)->#simd [32] s8
    func vecSatSub(value1, value2: #simd [8] u16)->#simd [8] u16
    func vecSatSub(value1, value2: #simd [16] u16)->#simd [16] u16
    func vecSatSub(value1, value2: #simd [8] s16)->#simd [8] s16
    func vecSatSub(value1, value2: #simd [16] s16)->#simd [16] s16

    // Narrows and clamps the lanes of 'low' and 'high' to the destination range.
    //
    // Saturating narrowing packs: the lanes of 'low' land in the low half of the result and the lanes of
    // 'high' in the high half, each clamped to the destination range.
    func vecNarrowSatU(low, high: #simd [8] s16)->#simd [16] u8
    func vecNarrowSatU(low, high: #simd [16] s16)->#simd [32] u8
    func vecNarrowSatU(low, high: #simd [4] s32)->#simd [8] u16
    func vecNarrowSatU(low, high: #simd [8] s32)->#simd [16] u16
    func vecNarrowSatS(low, high: #simd [8] s16)->#simd [16] s8
    func vecNarrowSatS(low, high: #simd [16] s16)->#simd [32] s8
    func vecNarrowSatS(low, high: #simd [4] s32)->#simd [8] s16
    func vecNarrowSatS(low, high: #simd [8] s32)->#simd [16] s16

    // Alternates the lanes of 'value1' and 'value2', from the low or the high half of each.
    //
    // A 32-byte vector does so inside each of its sixteen-byte halves: the low lanes of the result come
    // from the low halves of the sources, and its high lanes from their high halves.
    func vecInterleaveLo(value1, value2: #simd [16] u8)->#simd [16] u8
    func vecInterleaveLo(value1, value2: #simd [32] u8)->#simd [32] u8
    func vecInterleaveLo(value1, value2: #simd [8] u16)->#simd [8] u16
    func vecInterleaveLo(value1, value2: #simd [16] u16)->#simd [16] u16
    func vecInterleaveLo(value1, value2: #simd [4] u32)->#simd [4] u32
    func vecInterleaveLo(value1, value2: #simd [8] u32)->#simd [8] u32
    func vecInterleaveLo(value1, value2: #simd [2] u64)->#simd [2] u64
    func vecInterleaveLo(value1, value2: #simd [4] u64)->#simd [4] u64
    func vecInterleaveHi(value1, value2: #simd [16] u8)->#simd [16] u8
    func vecInterleaveHi(value1, value2: #simd [32] u8)->#simd [32] u8
    func vecInterleaveHi(value1, value2: #simd [8] u16)->#simd [8] u16
    func vecInterleaveHi(value1, value2: #simd [16] u16)->#simd [16] u16
    func vecInterleaveHi(value1, value2: #simd [4] u32)->#simd [4] u32
    func vecInterleaveHi(value1, value2: #simd [8] u32)->#simd [8] u32
    func vecInterleaveHi(value1, value2: #simd [2] u64)->#simd [2] u64
    func vecInterleaveHi(value1, value2: #simd [4] u64)->#simd [4] u64

    // Widens the low or high half of the lanes to double their width.
    //
    // Unsigned lanes are zero-extended; signed lanes are sign-extended.
    func vecWidenLo(value: #simd [16] u8)->#simd [8] u16
    func vecWidenLo(value: #simd [32] u8)->#simd [16] u16
    func vecWidenLo(value: #simd [16] s8)->#simd [8] s16
    func vecWidenLo(value: #simd [32] s8)->#simd [16] s16
    func vecWidenLo(value: #simd [8] u16)->#simd [4] u32
    func vecWidenLo(value: #simd [16] u16)->#simd [8] u32
    func vecWidenLo(value: #simd [8] s16)->#simd [4] s32
    func vecWidenLo(value: #simd [16] s16)->#simd [8] s32
    func vecWidenLo(value: #simd [4] u32)->#simd [2] u64
    func vecWidenLo(value: #simd [8] u32)->#simd [4] u64
    func vecWidenLo(value: #simd [4] s32)->#simd [2] s64
    func vecWidenLo(value: #simd [8] s32)->#simd [4] s64
    func vecWidenHi(value: #simd [16] u8)->#simd [8] u16
    func vecWidenHi(value: #simd [32] u8)->#simd [16] u16
    func vecWidenHi(value: #simd [16] s8)->#simd [8] s16
    func vecWidenHi(value: #simd [32] s8)->#simd [16] s16
    func vecWidenHi(value: #simd [8] u16)->#simd [4] u32
    func vecWidenHi(value: #simd [16] u16)->#simd [8] u32
    func vecWidenHi(value: #simd [8] s16)->#simd [4] s32
    func vecWidenHi(value: #simd [16] s16)->#simd [8] s32
    func vecWidenHi(value: #simd [4] u32)->#simd [2] u64
    func vecWidenHi(value: #simd [8] u32)->#simd [4] u64
    func vecWidenHi(value: #simd [4] s32)->#simd [2] s64
    func vecWidenHi(value: #simd [8] s32)->#simd [4] s64

    // Rounding average: '(a + b + 1) >> 1' per lane, without overflow.
    func vecAvgRound(value1, value2: #simd [16] u8)->#simd [16] u8
    func vecAvgRound(value1, value2: #simd [32] u8)->#simd [32] u8
    func vecAvgRound(value1, value2: #simd [8] u16)->#simd [8] u16
    func vecAvgRound(value1, value2: #simd [16] u16)->#simd [16] u16

    // Pairwise multiply-add: lanes multiply pairwise and adjacent products add into double-width lanes.
    //
    // The unsigned/signed byte form saturates its 16-bit sums.
    func vecMulAddPairs(value1, value2: #simd [8] s16)->#simd [4] s32
    func vecMulAddPairs(value1, value2: #simd [16] s16)->#simd [8] s32
    func vecMulAddPairsSat(value1: #simd [16] u8, value2: #simd [16] s8)->#simd [8] s16
    func vecMulAddPairsSat(value1: #simd [32] u8, value2: #simd [32] s8)->#simd [16] s16

    // Adds adjacent pairs of signed 16-bit products to the matching signed 32-bit accumulator lane.
    //
    // Each accumulator wraps modulo 2^32. Guard calls with [[hasCpuFeature]] and `.PackedWordDot`.
    func vecDotAddPairs(accumulator: #simd [4] s32, left, right: #simd [8] s16)->#simd [4] s32
    func vecDotAddPairs(accumulator: #simd [8] s32, left, right: #simd [16] s16)->#simd [8] s32

    // Carry-less multiplication of one 64-bit half of each source into a full 128-bit product.
    //
    // Bit 0 of the constant 'selector' picks the half of 'value1' and bit 4 the half of 'value2'. This is what
    // CRC folding is made of.
    func vecCarrylessMul(value1, value2: #simd [2] u64, selector: u8)->#simd [2] u64

    // Computes one 128-bit product in each 16-byte half of the two vectors.
    // The constant selector chooses the 64-bit halves in both lanes.
    // Call only when [[hasCpuFeature]] reports `.WideCarrylessMultiply`.
    func vecCarrylessMul(value1, value2: #simd [4] u64, selector: u8)->#simd [4] u64

    // Updates each 128-bit lane of `value` with two carry-less products XORed with `addend`.
    //
    // The two constant selectors choose halves of `value` and `factor` as in [[vecCarrylessMul]].
    // Each pointer names 32 bytes and may be unaligned. The other ranges may overlap `value`.
    // Call only when [[hasCpuFeature]] reports `.WideCarrylessMultiply`.
    func vecCarrylessMul2XorPair(value: *[4] u64, factor, addend: *const ([4] u64), first, second: u8)

    // Updates each of four 128-bit lanes with two carry-less products XORed with the addend.
    //
    // The constant selectors and overlapping pointer rules match [[vecCarrylessMul2XorPair]].
    // Each pointer names 64 bytes. Call only when [[hasCpuFeature]] reports `.CarrylessMultiply512`.
    func vecCarrylessMul2XorQuad(value: *[8] u64, factor, addend: *const ([8] u64), first, second: u8)

    // Folds `groups` groups of 256 bytes across four 64-byte states.
    //
    // Rows 0 through 3 of `state` hold the states and row 4 holds a shared
    // vector of factors. Each step multiplies matching halves of state and
    // factors and XORs the products with input. Zero groups leave `state`
    // untouched. Only the four state rows are written, after all input is read.
    // Call when [[hasCpuFeature]] reports `.CarrylessMultiply512`.
    func vecCarrylessMul2XorQuad(state: *[5, 8] u64, input: [*] const u8, groups: u64)

    // Folds `groups` groups of 256 bytes across four 64-byte states.
    //
    // The six rows of `state` hold the four states, a shared vector of factors,
    // and a lane-local byte shuffle. Each step multiplies the matching halves of
    // the state and factors, then XORs the products with the shuffled input.
    // Zero groups leave `state` untouched. Only the four state rows are written,
    // after all input is read. Call when `.CarrylessMultiplyShuffle512` is available.
    func vecCarrylessMul2XorQuad(state: *[6, 8] u64, input: [*] const u8, groups: u64)

    // Sums groups of 64 input bytes and their weighted prefixes in four-byte lanes.
    //
    // Row 0 receives the lane sums. Row 1 receives the signed-weight products plus
    // 64 times the prior lane sum before each group. Both rows wrap modulo 2^32.
    // Input, weights and result may overlap. Both rows are stored after all reads.
    // Zero groups write zero rows without reading input or weights.
    // Call only when [[hasCpuFeature]] reports `.WideByteDot`.
    func vecWeightedByteSums(result: *[2, 16] u32, input: [*] const u8, weights: *const ([64] s8), groups: u64)

    // XORs the full carry-less products of sixteen 128-bit lanes.
    //
    // Each output byte of a shuffled input lane reads the input byte selected
    // by the low four bits of the matching shuffle byte. A set high bit selects
    // zero. The first shuffled lane is XORed with the low two words of
    // `result` before multiplication. Each factor occupies two little-endian
    // words. The four output words are written in increasing polynomial degree.
    // The three ranges may be unaligned and overlap. Call only when
    // [[hasCpuFeature]] reports `.CarrylessMultiply512`.
    func vecCarrylessProductSum16(result: *[4] u64, input: *const ([256] u8), factors: *const ([32] u64), shuffle: #simd [16] u8)

    // Adds the low 52 bits of each product to its 64-bit accumulator lane.
    // Multiplies the low 52 bits of each factor. Requires [[Swag.CpuFeature.MultiplyAdd52]].
    func vecMultiplyAdd52Low(accumulator, left, right: #simd [2] u64)->#simd [2] u64
    func vecMultiplyAdd52Low(accumulator, left, right: #simd [4] u64)->#simd [4] u64

    // Adds bits 52 through 103 of each product to its 64-bit accumulator lane.
    // Multiplies the low 52 bits of each factor. Requires [[Swag.CpuFeature.MultiplyAdd52]].
    func vecMultiplyAdd52High(accumulator, left, right: #simd [2] u64)->#simd [2] u64
    func vecMultiplyAdd52High(accumulator, left, right: #simd [4] u64)->#simd [4] u64

    // Starts extending four SHA-1 message words from the first two message vectors.
    //
    // Each vector holds its earlier words in higher-numbered lanes. Call only when
    // [[hasCpuFeature]] reports `.Sha`.
    func vecSha1Schedule1(older, newer: #simd [4] u32)->#simd [4] u32

    // Finishes extending four SHA-1 message words after they are combined with the third vector.
    // Call only when [[hasCpuFeature]] reports `.Sha`.
    func vecSha1Schedule2(partial, newest: #simd [4] u32)->#simd [4] u32

    // Adds the next SHA-1 E state derived from the previous ABCD vector to the first message word.
    // Call only when [[hasCpuFeature]] reports `.Sha`.
    func vecSha1NextE(previous, words: #simd [4] u32)->#simd [4] u32

    // Applies four SHA-1 rounds to the ABCD vector.
    //
    // The input message includes E in its highest lane. The low two bits of the constant `phase`
    // select the SHA-1 round function and constant. Call only when [[hasCpuFeature]] reports `.Sha`.
    func vecSha1Rounds4(state, words: #simd [4] u32, phase: u8)->#simd [4] u32

    // Starts extending four SHA-256 message words from the first two message vectors.
    //
    // Each vector holds its earlier words in lower-numbered lanes. Call only when
    // [[hasCpuFeature]] reports `.Sha`.
    func vecSha256Schedule1(older, newer: #simd [4] u32)->#simd [4] u32

    // Finishes extending four SHA-256 message words after they are combined with the third vector.
    // Call only when [[hasCpuFeature]] reports `.Sha`.
    func vecSha256Schedule2(partial, newest: #simd [4] u32)->#simd [4] u32

    // Applies two SHA-256 rounds and returns the new ABEF vector.
    //
    // State words are in reverse lane order within each vector. The two low message words include
    // their round constants. Call only when [[hasCpuFeature]] reports `.Sha`.
    func vecSha256Rounds2(cdgh, abef, words: #simd [4] u32)->#simd [4] u32

    // Applies SubBytes, ShiftRows, MixColumns and AddRoundKey to an AES state.
    //
    // Bytes follow AES column order. Call only when [[Swag.hasCpuFeature]] reports `.Aes`.
    func vecAesEncryptRound(state, roundKey: #simd [16] u8)->#simd [16] u8

    // Applies the AES round independently to each 16-byte half.
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.WideAes`.
    func vecAesEncryptRound(state, roundKey: #simd [8] u32)->#simd [8] u32

    // Applies SubBytes, ShiftRows and AddRoundKey to the final AES encryption round.
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.Aes`.
    func vecAesEncryptLastRound(state, roundKey: #simd [16] u8)->#simd [16] u8

    // Applies the AES round independently to each 16-byte half.
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.WideAes`.
    func vecAesEncryptLastRound(state, roundKey: #simd [8] u32)->#simd [8] u32

    // Applies the equivalent inverse cipher round to an AES state.
    //
    // Pass the round key after [[Swag.vecAesInverseMixColumns]]. Call only when [[Swag.hasCpuFeature]] reports `.Aes`.
    func vecAesDecryptRound(state, roundKey: #simd [16] u8)->#simd [16] u8

    // Applies the AES round independently to each 16-byte half.
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.WideAes`.
    func vecAesDecryptRound(state, roundKey: #simd [8] u32)->#simd [8] u32

    // Applies InvShiftRows, InvSubBytes and AddRoundKey to the final AES decryption round.
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.Aes`.
    func vecAesDecryptLastRound(state, roundKey: #simd [16] u8)->#simd [16] u8

    // Applies the AES round independently to each 16-byte half.
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.WideAes`.
    func vecAesDecryptLastRound(state, roundKey: #simd [8] u32)->#simd [8] u32

    // Applies InvMixColumns to an AES round key for [[Swag.vecAesDecryptRound]].
    //
    // Call only when [[Swag.hasCpuFeature]] reports `.Aes`.
    func vecAesInverseMixColumns(roundKey: #simd [16] u8)->#simd [16] u8

    // The high half of each lane product, using the lane type's signedness.
    //
    // The half of a lane product that '*' drops: lane 'i' answers the bits above the lane width of the full
    // product of both lane 'i' values, read as the lane type is signed or not. The two together are the whole
    // product, low lanes in 'Swag.vecInterleaveLo' and high lanes in 'Swag.vecInterleaveHi'.
    func vecMulHigh(value1, value2: #simd [16] u8)->#simd [16] u8
    func vecMulHigh(value1, value2: #simd [32] u8)->#simd [32] u8
    func vecMulHigh(value1, value2: #simd [16] s8)->#simd [16] s8
    func vecMulHigh(value1, value2: #simd [32] s8)->#simd [32] s8
    func vecMulHigh(value1, value2: #simd [8] u16)->#simd [8] u16
    func vecMulHigh(value1, value2: #simd [16] u16)->#simd [16] u16
    func vecMulHigh(value1, value2: #simd [8] s16)->#simd [8] s16
    func vecMulHigh(value1, value2: #simd [16] s16)->#simd [16] s16
    func vecMulHigh(value1, value2: #simd [4] u32)->#simd [4] u32
    func vecMulHigh(value1, value2: #simd [8] u32)->#simd [8] u32
    func vecMulHigh(value1, value2: #simd [4] s32)->#simd [4] s32
    func vecMulHigh(value1, value2: #simd [8] s32)->#simd [8] s32
    func vecMulHigh(value1, value2: #simd [2] u64)->#simd [2] u64
    func vecMulHigh(value1, value2: #simd [4] u64)->#simd [4] u64
    func vecMulHigh(value1, value2: #simd [2] s64)->#simd [2] s64
    func vecMulHigh(value1, value2: #simd [4] s64)->#simd [4] s64

    // Multiplies signed Q15 lanes and rounds the product back to Q15.
    //
    // The result is the low 16 bits of `(a * b + 16384) >> 15`, with an arithmetic shift.
    // A tie rounds toward positive infinity. Multiplying two minimum lanes wraps to the minimum.
    func vecMulRoundQ15(value1, value2: #simd [8] s16)->#simd [8] s16
    func vecMulRoundQ15(value1, value2: #simd [16] s16)->#simd [16] s16

    // Sums absolute byte differences in each 64-bit lane.
    //
    // Eight adjacent bytes reduce into the matching unsigned 64-bit lane.
    func vecSumAbsDiff(value1, value2: #simd [16] u8)->#simd [2] u64
    func vecSumAbsDiff(value1, value2: #simd [32] u8)->#simd [4] u64
    func vecSumAbsDiff(value1, value2: #simd [16] s8)->#simd [2] u64
    func vecSumAbsDiff(value1, value2: #simd [32] s8)->#simd [4] u64

    // Horizontal reductions: every lane combines into one scalar of the lane type.
    //
    // Adjacent lanes combine first and their results after, so the order is a balanced tree over the lane
    // index. Integer sums wrap, and the float minimum and maximum follow the element-wise 'Swag.min' and
    // 'Swag.max', which answer their second operand when either side is a NaN.
    func vecReduceAdd(value: #simd [16] u8)->u8
    func vecReduceAdd(value: #simd [32] u8)->u8
    func vecReduceAdd(value: #simd [16] s8)->s8
    func vecReduceAdd(value: #simd [32] s8)->s8
    func vecReduceAdd(value: #simd [8] u16)->u16
    func vecReduceAdd(value: #simd [16] u16)->u16
    func vecReduceAdd(value: #simd [8] s16)->s16
    func vecReduceAdd(value: #simd [16] s16)->s16
    func vecReduceAdd(value: #simd [4] u32)->u32
    func vecReduceAdd(value: #simd [8] u32)->u32
    func vecReduceAdd(value: #simd [4] s32)->s32
    func vecReduceAdd(value: #simd [8] s32)->s32
    func vecReduceAdd(value: #simd [2] u64)->u64
    func vecReduceAdd(value: #simd [4] u64)->u64
    func vecReduceAdd(value: #simd [2] s64)->s64
    func vecReduceAdd(value: #simd [4] s64)->s64
    func vecReduceAdd(value: #simd [4] f32)->f32
    func vecReduceAdd(value: #simd [8] f32)->f32
    func vecReduceAdd(value: #simd [2] f64)->f64
    func vecReduceAdd(value: #simd [4] f64)->f64
    func vecReduceMin(value: #simd [16] u8)->u8
    func vecReduceMin(value: #simd [32] u8)->u8
    func vecReduceMin(value: #simd [16] s8)->s8
    func vecReduceMin(value: #simd [32] s8)->s8
    func vecReduceMin(value: #simd [8] u16)->u16
    func vecReduceMin(value: #simd [16] u16)->u16
    func vecReduceMin(value: #simd [8] s16)->s16
    func vecReduceMin(value: #simd [16] s16)->s16
    func vecReduceMin(value: #simd [4] u32)->u32
    func vecReduceMin(value: #simd [8] u32)->u32
    func vecReduceMin(value: #simd [4] s32)->s32
    func vecReduceMin(value: #simd [8] s32)->s32
    func vecReduceMin(value: #simd [2] u64)->u64
    func vecReduceMin(value: #simd [4] u64)->u64
    func vecReduceMin(value: #simd [2] s64)->s64
    func vecReduceMin(value: #simd [4] s64)->s64
    func vecReduceMin(value: #simd [4] f32)->f32
    func vecReduceMin(value: #simd [8] f32)->f32
    func vecReduceMin(value: #simd [2] f64)->f64
    func vecReduceMin(value: #simd [4] f64)->f64
    func vecReduceMax(value: #simd [16] u8)->u8
    func vecReduceMax(value: #simd [32] u8)->u8
    func vecReduceMax(value: #simd [16] s8)->s8
    func vecReduceMax(value: #simd [32] s8)->s8
    func vecReduceMax(value: #simd [8] u16)->u16
    func vecReduceMax(value: #simd [16] u16)->u16
    func vecReduceMax(value: #simd [8] s16)->s16
    func vecReduceMax(value: #simd [16] s16)->s16
    func vecReduceMax(value: #simd [4] u32)->u32
    func vecReduceMax(value: #simd [8] u32)->u32
    func vecReduceMax(value: #simd [4] s32)->s32
    func vecReduceMax(value: #simd [8] s32)->s32
    func vecReduceMax(value: #simd [2] u64)->u64
    func vecReduceMax(value: #simd [4] u64)->u64
    func vecReduceMax(value: #simd [2] s64)->s64
    func vecReduceMax(value: #simd [4] s64)->s64
    func vecReduceMax(value: #simd [4] f32)->f32
    func vecReduceMax(value: #simd [8] f32)->f32
    func vecReduceMax(value: #simd [2] f64)->f64
    func vecReduceMax(value: #simd [4] f64)->f64
    func vecReduceAnd(value: #simd [16] u8)->u8
    func vecReduceAnd(value: #simd [32] u8)->u8
    func vecReduceAnd(value: #simd [16] s8)->s8
    func vecReduceAnd(value: #simd [32] s8)->s8
    func vecReduceAnd(value: #simd [8] u16)->u16
    func vecReduceAnd(value: #simd [16] u16)->u16
    func vecReduceAnd(value: #simd [8] s16)->s16
    func vecReduceAnd(value: #simd [16] s16)->s16
    func vecReduceAnd(value: #simd [4] u32)->u32
    func vecReduceAnd(value: #simd [8] u32)->u32
    func vecReduceAnd(value: #simd [4] s32)->s32
    func vecReduceAnd(value: #simd [8] s32)->s32
    func vecReduceAnd(value: #simd [2] u64)->u64
    func vecReduceAnd(value: #simd [4] u64)->u64
    func vecReduceAnd(value: #simd [2] s64)->s64
    func vecReduceAnd(value: #simd [4] s64)->s64
    func vecReduceOr(value: #simd [16] u8)->u8
    func vecReduceOr(value: #simd [32] u8)->u8
    func vecReduceOr(value: #simd [16] s8)->s8
    func vecReduceOr(value: #simd [32] s8)->s8
    func vecReduceOr(value: #simd [8] u16)->u16
    func vecReduceOr(value: #simd [16] u16)->u16
    func vecReduceOr(value: #simd [8] s16)->s16
    func vecReduceOr(value: #simd [16] s16)->s16
    func vecReduceOr(value: #simd [4] u32)->u32
    func vecReduceOr(value: #simd [8] u32)->u32
    func vecReduceOr(value: #simd [4] s32)->s32
    func vecReduceOr(value: #simd [8] s32)->s32
    func vecReduceOr(value: #simd [2] u64)->u64
    func vecReduceOr(value: #simd [4] u64)->u64
    func vecReduceOr(value: #simd [2] s64)->s64
    func vecReduceOr(value: #simd [4] s64)->s64
    func vecReduceXor(value: #simd [16] u8)->u8
    func vecReduceXor(value: #simd [32] u8)->u8
    func vecReduceXor(value: #simd [16] s8)->s8
    func vecReduceXor(value: #simd [32] s8)->s8
    func vecReduceXor(value: #simd [8] u16)->u16
    func vecReduceXor(value: #simd [16] u16)->u16
    func vecReduceXor(value: #simd [8] s16)->s16
    func vecReduceXor(value: #simd [16] s16)->s16
    func vecReduceXor(value: #simd [4] u32)->u32
    func vecReduceXor(value: #simd [8] u32)->u32
    func vecReduceXor(value: #simd [4] s32)->s32
    func vecReduceXor(value: #simd [8] s32)->s32
    func vecReduceXor(value: #simd [2] u64)->u64
    func vecReduceXor(value: #simd [4] u64)->u64
    func vecReduceXor(value: #simd [2] s64)->s64
    func vecReduceXor(value: #simd [4] s64)->s64

    // Converts float lanes to signed 32-bit integers by truncating toward zero.
    //
    // NaN and values outside the destination range become 's32.Min'.
    func vecTruncToS32(value: #simd [4] f32)->#simd [4] s32
    func vecTruncToS32(value: #simd [8] f32)->#simd [8] s32

    // Indexed memory load: result lane i reads base[indices[i]].
    //
    // Every index must be at most 's32.Max' and designate a readable element.
    func vecGather(base: [*] const s32, indices: #simd [4] u32)->#simd [4] s32
    func vecGather(base: [*] const s32, indices: #simd [8] u32)->#simd [8] s32

    // Selects source bytes using the low four bits of each table byte.
    //
    // A result byte becomes zero when the matching table byte has its high bit set.
    func vecPermute(value: #simd [16] u8, table: #simd [16] u8)->#simd [16] u8

    // Selects bytes independently within each sixteen-byte half.
    func vecPermute(value: #simd [32] u8, table: #simd [32] u8)->#simd [32] u8

    // Lane permutation.
    //
    // Result lane 'i' takes the lane the matching pattern lane names, the index reduced modulo the lane count
    // so no pattern is out of range. A pattern known at compile time selects an immediate form where the
    // target has one. A run-time pattern uses the dynamic byte permute for 16-byte vectors.
    // The '[8] u32' overload permutes dwords across the full 32-byte vector.
    func vecShuffle(value: #simd [16] u8, pattern: #simd [16] u8)->#simd [16] u8
    func vecShuffle(value: #simd [16] s8, pattern: #simd [16] u8)->#simd [16] s8
    func vecShuffle(value: #simd [8] u16, pattern: #simd [8] u16)->#simd [8] u16
    func vecShuffle(value: #simd [8] s16, pattern: #simd [8] u16)->#simd [8] s16
    func vecShuffle(value: #simd [4] u32, pattern: #simd [4] u32)->#simd [4] u32
    func vecShuffle(value: #simd [8] u32, pattern: #simd [8] u32)->#simd [8] u32
    func vecShuffle(value: #simd [4] s32, pattern: #simd [4] u32)->#simd [4] s32
    func vecShuffle(value: #simd [8] s32, pattern: #simd [8] u32)->#simd [8] s32
    func vecShuffle(value: #simd [2] u64, pattern: #simd [2] u64)->#simd [2] u64
    func vecShuffle(value: #simd [4] u64, pattern: #simd [4] u64)->#simd [4] u64
    func vecShuffle(value: #simd [2] s64, pattern: #simd [2] u64)->#simd [2] s64
    func vecShuffle(value: #simd [4] s64, pattern: #simd [4] u64)->#simd [4] s64
    func vecShuffle(value: #simd [4] f32, pattern: #simd [4] u32)->#simd [4] f32
    func vecShuffle(value: #simd [8] f32, pattern: #simd [8] u32)->#simd [8] f32
    func vecShuffle(value: #simd [2] f64, pattern: #simd [2] u64)->#simd [2] f64
    func vecShuffle(value: #simd [4] f64, pattern: #simd [4] u64)->#simd [4] f64

    // Shuffles lanes selected from two vectors.
    //
    // An index below the lane count reads 'value1'. An index at or above it reads
    // 'value2' at the index minus the lane count. The index wraps around the total lane count.
    func vecShuffle2(value1, value2: #simd [16] u8, pattern: #simd [16] u8)->#simd [16] u8
    func vecShuffle2(value1, value2: #simd [16] s8, pattern: #simd [16] u8)->#simd [16] s8
    func vecShuffle2(value1, value2: #simd [8] u16, pattern: #simd [8] u16)->#simd [8] u16
    func vecShuffle2(value1, value2: #simd [8] s16, pattern: #simd [8] u16)->#simd [8] s16
    func vecShuffle2(value1, value2: #simd [4] u32, pattern: #simd [4] u32)->#simd [4] u32
    func vecShuffle2(value1, value2: #simd [8] u32, pattern: #simd [8] u32)->#simd [8] u32
    func vecShuffle2(value1, value2: #simd [4] s32, pattern: #simd [4] u32)->#simd [4] s32
    func vecShuffle2(value1, value2: #simd [8] s32, pattern: #simd [8] u32)->#simd [8] s32
    func vecShuffle2(value1, value2: #simd [2] u64, pattern: #simd [2] u64)->#simd [2] u64
    func vecShuffle2(value1, value2: #simd [4] u64, pattern: #simd [4] u64)->#simd [4] u64
    func vecShuffle2(value1, value2: #simd [2] s64, pattern: #simd [2] u64)->#simd [2] s64
    func vecShuffle2(value1, value2: #simd [4] s64, pattern: #simd [4] u64)->#simd [4] s64
    func vecShuffle2(value1, value2: #simd [4] f32, pattern: #simd [4] u32)->#simd [4] f32
    func vecShuffle2(value1, value2: #simd [8] f32, pattern: #simd [8] u32)->#simd [8] f32
    func vecShuffle2(value1, value2: #simd [2] f64, pattern: #simd [2] u64)->#simd [2] f64
    func vecShuffle2(value1, value2: #simd [4] f64, pattern: #simd [4] u64)->#simd [4] f64

    // Sixteen bytes of the concatenation of 'low' and 'high', starting at byte 'count' of it.
    //
    // A byte past the thirty-two is zero.
    func vecAlign(low, high: #simd [16] u8, count: u8)->#simd [16] u8
    func vecAlign(low, high: #simd [32] u8, count: u8)->#simd [32] u8
    func vecAlign(low, high: #simd [16] s8, count: u8)->#simd [16] s8
    func vecAlign(low, high: #simd [32] s8, count: u8)->#simd [32] s8
    func vecAlign(low, high: #simd [8] u16, count: u8)->#simd [8] u16
    func vecAlign(low, high: #simd [16] u16, count: u8)->#simd [16] u16
    func vecAlign(low, high: #simd [8] s16, count: u8)->#simd [8] s16
    func vecAlign(low, high: #simd [16] s16, count: u8)->#simd [16] s16
    func vecAlign(low, high: #simd [4] u32, count: u8)->#simd [4] u32
    func vecAlign(low, high: #simd [8] u32, count: u8)->#simd [8] u32
    func vecAlign(low, high: #simd [4] s32, count: u8)->#simd [4] s32
    func vecAlign(low, high: #simd [8] s32, count: u8)->#simd [8] s32
    func vecAlign(low, high: #simd [2] u64, count: u8)->#simd [2] u64
    func vecAlign(low, high: #simd [4] u64, count: u8)->#simd [4] u64
    func vecAlign(low, high: #simd [2] s64, count: u8)->#simd [2] s64
    func vecAlign(low, high: #simd [4] s64, count: u8)->#simd [4] s64
    func vecAlign(low, high: #simd [4] f32, count: u8)->#simd [4] f32
    func vecAlign(low, high: #simd [8] f32, count: u8)->#simd [8] f32
    func vecAlign(low, high: #simd [2] f64, count: u8)->#simd [2] f64
    func vecAlign(low, high: #simd [4] f64, count: u8)->#simd [4] f64

    // Per-lane select: lanes of 'ifTrue' where the mask lane is all-ones, lanes of 'ifFalse' where it is all-zeros.
    func vecSelect(mask, ifTrue, ifFalse: #simd [16] u8)->#simd [16] u8
    func vecSelect(mask, ifTrue, ifFalse: #simd [32] u8)->#simd [32] u8
    func vecSelect(mask: #simd [8] u16, ifTrue, ifFalse: #simd [8] s16)->#simd [8] s16
    func vecSelect(mask: #simd [16] u16, ifTrue, ifFalse: #simd [16] s16)->#simd [16] s16
    func vecSelect(mask, ifTrue, ifFalse: #simd [8] u16)->#simd [8] u16
    func vecSelect(mask, ifTrue, ifFalse: #simd [16] u16)->#simd [16] u16
    func vecSelect(mask: #simd [4] u32, ifTrue, ifFalse: #simd [4] s32)->#simd [4] s32
    func vecSelect(mask: #simd [8] u32, ifTrue, ifFalse: #simd [8] s32)->#simd [8] s32
    func vecSelect(mask, ifTrue, ifFalse: #simd [4] u32)->#simd [4] u32
    func vecSelect(mask, ifTrue, ifFalse: #simd [8] u32)->#simd [8] u32
    func vecSelect(mask: #simd [4] u32, ifTrue, ifFalse: #simd [4] f32)->#simd [4] f32
    func vecSelect(mask: #simd [8] u32, ifTrue, ifFalse: #simd [8] f32)->#simd [8] f32
    func vecSelect(mask: #simd [2] u64, ifTrue, ifFalse: #simd [2] f64)->#simd [2] f64
    func vecSelect(mask: #simd [4] u64, ifTrue, ifFalse: #simd [4] f64)->#simd [4] f64
    func vecSelect(mask, ifTrue, ifFalse: #simd [2] u64)->#simd [2] u64
    func vecSelect(mask, ifTrue, ifFalse: #simd [4] u64)->#simd [4] u64
    func vecSelect(mask: #simd [2] u64, ifTrue, ifFalse: #simd [2] s64)->#simd [2] s64
    func vecSelect(mask: #simd [4] u64, ifTrue, ifFalse: #simd [4] s64)->#simd [4] s64
    func vecSelect(mask: #simd [16] u8, ifTrue, ifFalse: #simd [16] s8)->#simd [16] s8
    func vecSelect(mask: #simd [32] u8, ifTrue, ifFalse: #simd [32] s8)->#simd [32] s8

    // Lane sign bits gathered into the low bits of an integer: one bit per lane, lane zero in bit zero.
    func vecMask(value: #simd [16] u8)->u32
    func vecMask(value: #simd [32] u8)->u32
    func vecMask(value: #simd [8] u16)->u32
    func vecMask(value: #simd [16] u16)->u32
    func vecMask(value: #simd [4] u32)->u32
    func vecMask(value: #simd [8] u32)->u32
    func vecMask(value: #simd [2] u64)->u32
    func vecMask(value: #simd [4] u64)->u32

    // True when any (respectively every) mask lane is all-ones.
    func vecAny(value: #simd [16] u8)->bool
    func vecAny(value: #simd [32] u8)->bool
    func vecAny(value: #simd [8] u16)->bool
    func vecAny(value: #simd [16] u16)->bool
    func vecAny(value: #simd [4] u32)->bool
    func vecAny(value: #simd [8] u32)->bool
    func vecAny(value: #simd [2] u64)->bool
    func vecAny(value: #simd [4] u64)->bool
    func vecAll(value: #simd [16] u8)->bool
    func vecAll(value: #simd [32] u8)->bool
    func vecAll(value: #simd [8] u16)->bool
    func vecAll(value: #simd [16] u16)->bool
    func vecAll(value: #simd [4] u32)->bool
    func vecAll(value: #simd [8] u32)->bool
    func vecAll(value: #simd [2] u64)->bool
    func vecAll(value: #simd [4] u64)->bool
}

#[Swag.ConstExpr]
{
    // Trigonometric functions.
    func sin(value: f32)->f32
    func sin(value: f64)->f64
    func cos(value: f32)->f32
    func cos(value: f64)->f64
    func tan(value: f32)->f32
    func tan(value: f64)->f64

    // Hyperbolic trigonometric functions.
    func sinh(value: f32)->f32
    func sinh(value: f64)->f64
    func cosh(value: f32)->f32
    func cosh(value: f64)->f64
    func tanh(value: f32)->f32
    func tanh(value: f64)->f64

    // Inverse trigonometric functions.
    func asin(value: f32)->f32
    func asin(value: f64)->f64
    func acos(value: f32)->f32
    func acos(value: f64)->f64
    func atan(value: f32)->f32
    func atan(value: f64)->f64

    // Logarithms.
    func log(value: f32)->f32
    func log(value: f64)->f64
    func log2(value: f32)->f32
    func log2(value: f64)->f64
    func log10(value: f32)->f32
    func log10(value: f64)->f64

    // Exponentials and power.
    func exp(value: f32)->f32
    func exp(value: f64)->f64
    func exp2(value: f32)->f32
    func exp2(value: f64)->f64
    func pow(value1, value2: f32)->f32
    func pow(value1, value2: f64)->f64

    // Arctangent of y/x with quadrant selection.
    func atan2(value1, value2: f32)->f32
    func atan2(value1, value2: f64)->f64
}

// Vectors of two and three 32-bit lanes, which take 8 and 12 bytes, and the functions that compute one lane
// after the other for every size. A number given beside a vector stands for a vector filled with it.
{
    // Element-wise minimum and maximum.
    func min(value1, value2: #simd [2] f32)->#simd [2] f32
    func min(value1, value2: #simd [3] f32)->#simd [3] f32
    func min(value1, value2: #simd [2] s32)->#simd [2] s32
    func min(value1, value2: #simd [3] s32)->#simd [3] s32
    func min(value1, value2: #simd [2] u32)->#simd [2] u32
    func min(value1, value2: #simd [3] u32)->#simd [3] u32
    func max(value1, value2: #simd [2] f32)->#simd [2] f32
    func max(value1, value2: #simd [3] f32)->#simd [3] f32
    func max(value1, value2: #simd [2] s32)->#simd [2] s32
    func max(value1, value2: #simd [3] s32)->#simd [3] s32
    func max(value1, value2: #simd [2] u32)->#simd [2] u32
    func max(value1, value2: #simd [3] u32)->#simd [3] u32

    // Element-wise absolute value. The minimum integer wraps back to itself.
    func abs(value: #simd [2] f32)->#simd [2] f32
    func abs(value: #simd [3] f32)->#simd [3] f32
    func abs(value: #simd [2] s32)->#simd [2] s32
    func abs(value: #simd [3] s32)->#simd [3] s32

    // Element-wise square root and rounding.
    func sqrt(value: #simd [2] f32)->#simd [2] f32
    func sqrt(value: #simd [3] f32)->#simd [3] f32
    func floor(value: #simd [2] f32)->#simd [2] f32
    func floor(value: #simd [3] f32)->#simd [3] f32
    func ceil(value: #simd [2] f32)->#simd [2] f32
    func ceil(value: #simd [3] f32)->#simd [3] f32
    func trunc(value: #simd [2] f32)->#simd [2] f32
    func trunc(value: #simd [3] f32)->#simd [3] f32

    // Element-wise rounding to the nearest integer, halfway cases away from zero.
    func round(value: #simd [2] f32)->#simd [2] f32
    func round(value: #simd [3] f32)->#simd [3] f32
    func round(value: #simd [4] f32)->#simd [4] f32
    func round(value: #simd [8] f32)->#simd [8] f32
    func round(value: #simd [2] f64)->#simd [2] f64
    func round(value: #simd [4] f64)->#simd [4] f64

    // Element-wise product and sum, rounded twice, then rounded once.
    func mulAdd(value1, value2, value3: #simd [2] f32)->#simd [2] f32
    func mulAdd(value1, value2, value3: #simd [3] f32)->#simd [3] f32
    func fusedMulAdd(value1, value2, value3: #simd [2] f32)->#simd [2] f32
    func fusedMulAdd(value1, value2, value3: #simd [3] f32)->#simd [3] f32

    // Element-wise operations on the bits.
    func countOnes(value: #simd [2] u32)->#simd [2] u32
    func countOnes(value: #simd [3] u32)->#simd [3] u32
    func trailingZeros(value: #simd [2] u32)->#simd [2] u32
    func trailingZeros(value: #simd [3] u32)->#simd [3] u32
    func leadingZeros(value: #simd [2] u32)->#simd [2] u32
    func leadingZeros(value: #simd [3] u32)->#simd [3] u32
    func byteSwap(value: #simd [2] u32)->#simd [2] u32
    func byteSwap(value: #simd [3] u32)->#simd [3] u32
    func rol(value: #simd [2] u32, num: u8)->#simd [2] u32
    func rol(value: #simd [3] u32, num: u8)->#simd [3] u32
    func ror(value: #simd [2] u32, num: u8)->#simd [2] u32
    func ror(value: #simd [3] u32, num: u8)->#simd [3] u32

    // Element-wise powers, exponentials, logarithms and trigonometry.
    func pow(value1, value2: #simd [2] f32)->#simd [2] f32
    func pow(value1, value2: #simd [3] f32)->#simd [3] f32
    func pow(value1, value2: #simd [4] f32)->#simd [4] f32
    func pow(value1, value2: #simd [8] f32)->#simd [8] f32
    func pow(value1, value2: #simd [2] f64)->#simd [2] f64
    func pow(value1, value2: #simd [4] f64)->#simd [4] f64
    func atan2(value1, value2: #simd [2] f32)->#simd [2] f32
    func atan2(value1, value2: #simd [3] f32)->#simd [3] f32
    func atan2(value1, value2: #simd [4] f32)->#simd [4] f32
    func atan2(value1, value2: #simd [8] f32)->#simd [8] f32
    func atan2(value1, value2: #simd [2] f64)->#simd [2] f64
    func atan2(value1, value2: #simd [4] f64)->#simd [4] f64
    func sin(value: #simd [2] f32)->#simd [2] f32
    func sin(value: #simd [3] f32)->#simd [3] f32
    func sin(value: #simd [4] f32)->#simd [4] f32
    func sin(value: #simd [8] f32)->#simd [8] f32
    func sin(value: #simd [2] f64)->#simd [2] f64
    func sin(value: #simd [4] f64)->#simd [4] f64
    func cos(value: #simd [2] f32)->#simd [2] f32
    func cos(value: #simd [3] f32)->#simd [3] f32
    func cos(value: #simd [4] f32)->#simd [4] f32
    func cos(value: #simd [8] f32)->#simd [8] f32
    func cos(value: #simd [2] f64)->#simd [2] f64
    func cos(value: #simd [4] f64)->#simd [4] f64
    func tan(value: #simd [2] f32)->#simd [2] f32
    func tan(value: #simd [3] f32)->#simd [3] f32
    func tan(value: #simd [4] f32)->#simd [4] f32
    func tan(value: #simd [8] f32)->#simd [8] f32
    func tan(value: #simd [2] f64)->#simd [2] f64
    func tan(value: #simd [4] f64)->#simd [4] f64
    func asin(value: #simd [2] f32)->#simd [2] f32
    func asin(value: #simd [3] f32)->#simd [3] f32
    func asin(value: #simd [4] f32)->#simd [4] f32
    func asin(value: #simd [8] f32)->#simd [8] f32
    func asin(value: #simd [2] f64)->#simd [2] f64
    func asin(value: #simd [4] f64)->#simd [4] f64
    func acos(value: #simd [2] f32)->#simd [2] f32
    func acos(value: #simd [3] f32)->#simd [3] f32
    func acos(value: #simd [4] f32)->#simd [4] f32
    func acos(value: #simd [8] f32)->#simd [8] f32
    func acos(value: #simd [2] f64)->#simd [2] f64
    func acos(value: #simd [4] f64)->#simd [4] f64
    func atan(value: #simd [2] f32)->#simd [2] f32
    func atan(value: #simd [3] f32)->#simd [3] f32
    func atan(value: #simd [4] f32)->#simd [4] f32
    func atan(value: #simd [8] f32)->#simd [8] f32
    func atan(value: #simd [2] f64)->#simd [2] f64
    func atan(value: #simd [4] f64)->#simd [4] f64
    func sinh(value: #simd [2] f32)->#simd [2] f32
    func sinh(value: #simd [3] f32)->#simd [3] f32
    func sinh(value: #simd [4] f32)->#simd [4] f32
    func sinh(value: #simd [8] f32)->#simd [8] f32
    func sinh(value: #simd [2] f64)->#simd [2] f64
    func sinh(value: #simd [4] f64)->#simd [4] f64
    func cosh(value: #simd [2] f32)->#simd [2] f32
    func cosh(value: #simd [3] f32)->#simd [3] f32
    func cosh(value: #simd [4] f32)->#simd [4] f32
    func cosh(value: #simd [8] f32)->#simd [8] f32
    func cosh(value: #simd [2] f64)->#simd [2] f64
    func cosh(value: #simd [4] f64)->#simd [4] f64
    func tanh(value: #simd [2] f32)->#simd [2] f32
    func tanh(value: #simd [3] f32)->#simd [3] f32
    func tanh(value: #simd [4] f32)->#simd [4] f32
    func tanh(value: #simd [8] f32)->#simd [8] f32
    func tanh(value: #simd [2] f64)->#simd [2] f64
    func tanh(value: #simd [4] f64)->#simd [4] f64
    func exp(value: #simd [2] f32)->#simd [2] f32
    func exp(value: #simd [3] f32)->#simd [3] f32
    func exp(value: #simd [4] f32)->#simd [4] f32
    func exp(value: #simd [8] f32)->#simd [8] f32
    func exp(value: #simd [2] f64)->#simd [2] f64
    func exp(value: #simd [4] f64)->#simd [4] f64
    func exp2(value: #simd [2] f32)->#simd [2] f32
    func exp2(value: #simd [3] f32)->#simd [3] f32
    func exp2(value: #simd [4] f32)->#simd [4] f32
    func exp2(value: #simd [8] f32)->#simd [8] f32
    func exp2(value: #simd [2] f64)->#simd [2] f64
    func exp2(value: #simd [4] f64)->#simd [4] f64
    func log(value: #simd [2] f32)->#simd [2] f32
    func log(value: #simd [3] f32)->#simd [3] f32
    func log(value: #simd [4] f32)->#simd [4] f32
    func log(value: #simd [8] f32)->#simd [8] f32
    func log(value: #simd [2] f64)->#simd [2] f64
    func log(value: #simd [4] f64)->#simd [4] f64
    func log2(value: #simd [2] f32)->#simd [2] f32
    func log2(value: #simd [3] f32)->#simd [3] f32
    func log2(value: #simd [4] f32)->#simd [4] f32
    func log2(value: #simd [8] f32)->#simd [8] f32
    func log2(value: #simd [2] f64)->#simd [2] f64
    func log2(value: #simd [4] f64)->#simd [4] f64
    func log10(value: #simd [2] f32)->#simd [2] f32
    func log10(value: #simd [3] f32)->#simd [3] f32
    func log10(value: #simd [4] f32)->#simd [4] f32
    func log10(value: #simd [8] f32)->#simd [8] f32
    func log10(value: #simd [2] f64)->#simd [2] f64
    func log10(value: #simd [4] f64)->#simd [4] f64

    // Lanes chosen by a mask, and what the lanes of a mask or of a vector give together.
    func vecSelect(mask: #simd [2] u32, ifTrue, ifFalse: #simd [2] f32)->#simd [2] f32
    func vecSelect(mask: #simd [2] u32, ifTrue, ifFalse: #simd [2] s32)->#simd [2] s32
    func vecSelect(mask: #simd [2] u32, ifTrue, ifFalse: #simd [2] u32)->#simd [2] u32
    func vecSelect(mask: #simd [3] u32, ifTrue, ifFalse: #simd [3] f32)->#simd [3] f32
    func vecSelect(mask: #simd [3] u32, ifTrue, ifFalse: #simd [3] s32)->#simd [3] s32
    func vecSelect(mask: #simd [3] u32, ifTrue, ifFalse: #simd [3] u32)->#simd [3] u32
    func vecMask(value: #simd [2] u32)->u32
    func vecMask(value: #simd [3] u32)->u32
    func vecAny(value: #simd [2] u32)->bool
    func vecAny(value: #simd [3] u32)->bool
    func vecAll(value: #simd [2] u32)->bool
    func vecAll(value: #simd [3] u32)->bool
    func vecReduceAdd(value: #simd [2] f32)->f32
    func vecReduceAdd(value: #simd [3] f32)->f32
    func vecReduceAdd(value: #simd [2] s32)->s32
    func vecReduceAdd(value: #simd [3] s32)->s32
    func vecReduceAdd(value: #simd [2] u32)->u32
    func vecReduceAdd(value: #simd [3] u32)->u32
    func vecReduceMin(value: #simd [2] f32)->f32
    func vecReduceMin(value: #simd [3] f32)->f32
    func vecReduceMin(value: #simd [2] s32)->s32
    func vecReduceMin(value: #simd [3] s32)->s32
    func vecReduceMin(value: #simd [2] u32)->u32
    func vecReduceMin(value: #simd [3] u32)->u32
    func vecReduceMax(value: #simd [2] f32)->f32
    func vecReduceMax(value: #simd [3] f32)->f32
    func vecReduceMax(value: #simd [2] s32)->s32
    func vecReduceMax(value: #simd [3] s32)->s32
    func vecReduceMax(value: #simd [2] u32)->u32
    func vecReduceMax(value: #simd [3] u32)->u32
    func vecReduceAnd(value: #simd [2] s32)->s32
    func vecReduceAnd(value: #simd [3] s32)->s32
    func vecReduceAnd(value: #simd [2] u32)->u32
    func vecReduceAnd(value: #simd [3] u32)->u32
    func vecReduceOr(value: #simd [2] s32)->s32
    func vecReduceOr(value: #simd [3] s32)->s32
    func vecReduceOr(value: #simd [2] u32)->u32
    func vecReduceOr(value: #simd [3] u32)->u32
    func vecReduceXor(value: #simd [2] s32)->s32
    func vecReduceXor(value: #simd [3] s32)->s32
    func vecReduceXor(value: #simd [2] u32)->u32
    func vecReduceXor(value: #simd [3] u32)->u32

    // Sum of the products of the lanes.
    func vecDot(value1, value2: #simd [2] f32)->f32
    func vecDot(value1, value2: #simd [3] f32)->f32
    func vecDot(value1, value2: #simd [4] f32)->f32
    func vecDot(value1, value2: #simd [2] f64)->f64
    func vecDot(value1, value2: #simd [4] f64)->f64

    // Cross product.
    func vecCross(value1, value2: #simd [3] f32)->#simd [3] f32

    // Square root of the sum of the squares of the lanes. It is infinite when that sum overflows.
    func vecLength(value: #simd [2] f32)->f32
    func vecLength(value: #simd [3] f32)->f32
    func vecLength(value: #simd [4] f32)->f32
    func vecLength(value: #simd [2] f64)->f64
    func vecLength(value: #simd [4] f64)->f64

    // Vector divided by its length. A zero vector gives lanes that are not numbers.
    func vecNormalized(value: #simd [2] f32)->#simd [2] f32
    func vecNormalized(value: #simd [3] f32)->#simd [3] f32
    func vecNormalized(value: #simd [4] f32)->#simd [4] f32
    func vecNormalized(value: #simd [2] f64)->#simd [2] f64
    func vecNormalized(value: #simd [4] f64)->#simd [4] f64
}
