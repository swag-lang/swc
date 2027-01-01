#global #[Swag.StrictSafety]
#global private

/**
# The 'parallel for' Statement

'parallel for' runs the iterations of an index range across the process worker
pool and returns when every one of them has finished. It is the language form
of independent work: the body must produce the same result whatever order the
indices run in and whichever thread runs them.

The runtime adapts the number of partitions to observed iteration cost. Short
work can stay entirely on the calling thread, even when workers exist. An
unknown loop can execute an initial iteration before distributing the rest;
later calls reuse and periodically refresh the cost estimate. This is a
scheduling hint, not a time bound: changing inputs and uneven iteration costs
can change which execution plan is useful. On success, every iteration runs once,
and the statement still waits for all accepted work before returning.

The calling thread can execute the partition it is joining, including work
that partition explicitly joins in turn. It does not drain unrelated tasks
from the pool during the join. A partition that needs a lock held by its
caller can still deadlock; joining does not prove lock ordering correct.

Every iteration starts from the default allocator of the context, on the calling
thread too, and whatever allocator is installed around the statement. What an
iteration keeps can then not depend on the thread that ran it. A body that needs
another allocator captures it and installs it.

The statement names its index like an ordinary 'for', and states between
'|...|' what the body reaches from the enclosing scope. That capture list is
the same one a closure takes, and it is written rather than inferred: what the
body shares with other partitions is the whole safety question, so it is
visible at the loop instead of hidden inside it.
*/
#test
{
    var squares: [16] u64

    parallel for |ref squares| index in 16
    {
        squares[index] = index * index
    }

    Swag.require(squares[0] == 0)
    Swag.require(squares[15] == 225)
}

/**
# Choosing CPU Execution

'parallel for #cpu' explicitly runs on the CPU. It works without a GPU, a
Vulkan loader or a display. It uses the same worker pool and waits for every
accepted iteration before returning. Write '#cpu' immediately after 'for'.
The placement spelling also works with the fallible forms.
*/
#test
{
    var values: [4] u64
    expect parallel for #cpu |ref values| index in 2 until 4
    {
        values[index] = index + 10
    }

    Swag.require(values[1] == 0)
    Swag.require(values[2] == 12)
    Swag.require(values[3] == 13)
}

/**
# Automatic Placement of an Independent Map

Without a profile, an unqualified loop runs on the CPU. Install measured rates
with 'Swag.setParallelComputeProfile(ref profile)' to consider a GPU. This
copies a 'Swag.ComputeProfile' for the whole process. Pass 'null' to restore the
CPU default. 'Swag.setParallelFillProfile' enables the same policy for affine
fills alone.

An eligible affine fill assigns 'base + factor * cast(u32, i)' to the
reference-captured 'values[i]' of a fixed 'u32' array, using two literal
coefficients. A pointwise map can read 'source[i]' from one disjoint
'const' array and assign to 'values[i]'. Its expression may copy the value
or use the bitwise operators '&', '^' and '|', optionally with literals or a
value capture of type 'u32'. These operations have a result for every input.

The same profile can select a GPU for a grid with one immutable input.
A provable bitwise map may read the cell or an immediate clamped, wrapped
neighbor or its mirror. A rectangular bitwise map can read two immutable
arrays. The output must still be written at its own index.

A one-dimensional 'f32' map can copy from one input or combine two inputs at
the same index. For '+', '-' and '*', use '#[Swag.StrictFloat]' on the surrounding
function. The operands can read the captured arrays, a captured value of type
'f32', or immutable bindings derived from those reads. A 'Swag.grid2' map can use
one or two immutable 'f32' arrays with the same expression rules, reading the current
cell or an immediate neighbor through clamp, wrap or mirror. A strict 'f32' grid
can also use 'sampleOr' with immediate offsets and a literal border value. A 'Swag.grid3'
map can use the same expressions with one or two immutable 'f32' arrays read at the
current voxel. The inputs can share storage and must be disjoint from the destination.
GPU floating-point capability checks still apply.

The runtime compares costs including setup, input upload and readback.
A missing provider or a failed device attempt runs the original CPU loop.
The range bounds and captures are evaluated once. Wrap calls in
'Swag.traceParallelPlacement' to inspect the last eligible loop's decision,
source when present, and any typed error that caused a retry on CPU.
*/
#test
{
    var values: [8] u32
    parallel for |ref values| i in 2 until 7
    {
        values[i] = 100 + 3 * cast(u32, i)
    }

    Swag.require(values[1] == 0 and values[2] == 106)
    Swag.require(values[6] == 118 and values[7] == 0)
}

/**
# A Two-Dimensional Grid

'Swag.grid2(width, height)' returns a 'Swag.Grid2'. The loop recognizes the
type of the domain, so a variable or a function result works too. Both
dimensions are 'u32'. The compiler evaluates the domain once and computes
the number of cells in 'u64'. A zero width or height gives no iterations.

The read-only 'Swag.GridIndex2' of a turn carries the column 'x' and the
row 'y' as zero-based 'u32' coordinates. Its 'u64' field 'index' is the
row-major position, equal to 'y' times the width plus 'x'. The fields
'width' and 'height' hold the original dimensions. Iterations can run
in any order. Use 'index' when writing a flat array, since the same
column appears in every row.

CPU execution uses the ordinary range scheduler. The partition closure
stores both dimensions in eight bytes after its other captures, aligned
to four. This leaves up to 56 bytes for the user captures.

With '#gpu', capture one fixed array of 'u32' by reference. Write to
'pixels[cell.index]' and compute with 'cell.x', 'cell.y' or
'cast(u32, cell.index)'. The compiler generates 8 by 8 workgroups and
checks both coordinates before computing the flat address. The number of
cells must fit in 'u32' and in the destination array. A zero width or
height succeeds even without a device.

To transform a grid, add one 'const' input array of 'u32'. Read the same
cell or a neighbor and write once to 'output[cell.index]'. Both views must cover
the grid and their active regions must be disjoint. With an input, one
additional 'u32' value can be captured. It is evaluated once on the host.
The same arithmetic checks as for numeric ranges apply.

A forced '#gpu' transform can capture a second immutable 'u32' array. The
inputs each have the same direct reads and immediate neighbor operations.
Use a literal 'u32' fallback in 'sampleOr' when there are two inputs. The
immutable inputs may overlap, and each must be disjoint from the output.

With '#gpu', a transform can also use two 'f32' arrays and one optional 'f32'
value capture. Read the cell or an immediate neighbor with clamp, wrap, mirror
or a constant fallback. Copy values or combine them using addition, subtraction and
multiplication. This uses the strict floating-point controls of the
numeric-range form. A rectangular transform may also read a second
immutable 'f32' input instead of capturing a scalar value. Both inputs can
use independent immediate border rules. Constant fallbacks are literals,
and each input must be disjoint from the output.
*/
#test
{
    var pixels: [15] u32
    let shape = Swag.grid2(5, 3)
    parallel for |ref pixels| cell in shape
    {
        pixels[cell.index] = 100 * cell.y + cell.x
    }

    Swag.require(pixels[4] == 4 and pixels[5] == 100)
    Swag.require(pixels[14] == 204)
    expect parallel for #gpu |ref pixels| cell in Swag.grid2(5, 0)
    {
        pixels[cell.index] = 100 * cell.y + cell.x
    }
}

#test
{
    var input, output: [15] u32
    let shape = Swag.grid2(5, 3)
    let mask = 255_u32
    input[14] = 257
    catch parallel for #gpu |const input, ref output, mask| at in shape
    {
        let base = input[at.index]
        let mapped = base & mask
        output[at.index] = mapped ^ at.x ^ at.y
    }
    as error
    {
        Swag.require(error is Swag.ParallelComputeUnavailable)
        parallel for #cpu |const input, ref output, mask| at in shape
        {
            let base = input[at.index]
            let mapped = base & mask
            output[at.index] = mapped ^ at.x ^ at.y
        }
    }

    Swag.require(output[14] == 7 and input[14] == 257)
}

/**
# Reading Neighboring Cells

'input[cell.clampedIndex(dx, dy)]' reads the cell shifted by the given
column and row offsets. Each axis stops at its closest edge. For example,
the left neighbor of a cell in column zero is the cell itself, even on a
one-column grid.

Use 'wrappedIndex' to continue at the opposite edge. 'mirroredIndex' reflects
inside each edge without repeating the edge cell. On a column or row of size
one, both policies select its only coordinate.

'cell.sampleOr(input, dx, dy, outside)' reads a 'u32' or strict 'f32' array,
using 'outside' when either axis is out of bounds. A GPU kernel can pass a
literal of the element type or the optional scalar capture as the fallback.
The input must cover the grid.

CPU code accepts any 's32' offsets. A generated GPU kernel accepts the
literal offsets '-1', '0' and '1' on each axis for reads of the immutable
input. Each turn still writes only its own cell, so no synchronization
between neighboring turns is needed.
*/
#test
{
    var input, output: [6] u32
    input[2] = 10
    input[3] = 20
    input[4] = 30
    let shape = Swag.grid2(3, 2)
    parallel for #cpu |const input, ref output| cell in shape
    {
        output[cell.index] = input[cell.clampedIndex(-1, 0)]
    }

    Swag.require(output[3] == 20 and output[4] == 20 and output[5] == 30)
    expect parallel for #gpu |const input, ref output| cell in Swag.grid2(0, 2)
    {
        output[cell.index] = input[cell.clampedIndex(-1, 0)]
    }
}

/**
# A Three-Dimensional Grid

'Swag.grid3(width, height, depth)' produces a 'Swag.Grid3'. A
'Swag.GridIndex3' has read-only 'u32' coordinates 'x', 'y' and 'z'.
Its 'u64' index is '(z * height + y) * width + x'. A zero extent
makes the entire grid empty. The CPU partition captures the width and
height in eight bytes after the user captures, aligned to four.

The product of three 'u32' extents can exceed 'Swag.U64.Max'. A fallible
loop reports 'Swag.ParallelComputeRangeError' before the first iteration.
A plain loop stops on overflow. Use 'catch' for dimensions from an
untrusted source.

With '#gpu', capture one fixed array of 'u32' by reference and assign
one element at 'cell.index'. Use the coordinates and the index cast to
'u32' in the expression. The total must fit in the array and in 'u32'.
The compiler generates 4 by 4 by 4 workgroups with a guard on each axis.
A volume transform can read one disjoint 'const' input array of 'u32' at
'input[cell.index]' and capture an optional 'u32' scalar. The input must
also cover the entire volume. A strict 'f32' volume transform uses one
'f32' input and an optional scalar, or two immutable 'f32' inputs at the
same index. The inputs may share storage. Each input must cover the whole
volume and be disjoint from the destination. The same floating-point
operations as a numeric range are available.
*/
#test
{
    var voxels: [30] u32
    let shape = Swag.grid3(3, 5, 2)
    parallel for |ref voxels| cell in shape
    {
        voxels[cell.index] = 100 * cell.z + 10 * cell.y + cell.x
    }

    Swag.require(voxels[14] == 42 and voxels[15] == 100)
    Swag.require(voxels[29] == 142)
    expect parallel for #gpu |ref voxels| cell in Swag.grid3(3, 5, 0)
    {
        voxels[cell.index] = 100 * cell.z + 10 * cell.y + cell.x
    }
}

/**
# Requesting GPU Execution

'parallel for #gpu' waits for a hardware device to finish. Handle a possible
failure with 'try', 'catch', 'expect' or 'assume'. An empty range always
succeeds without opening a device.

For a numeric range, the body writes one element of a fixed array of 'u32' captured by reference.
Use 'a[i]' as the destination and 'cast(u32, i)' to compute with the index.
The index is absolute, even when the range starts above zero.

The compiler generates SPIR-V for arithmetic on the index and integer
literals that fit in 'u32'. Combine them with '+', '-', '*', '&', '|'
or '^'. Division and remainder need a positive literal divisor. A right
shift needs a literal count below 32. Write a constant as a single literal.
The body may read one or two fixed arrays of 'u32' captured with 'const'.
Use the loop index for every read. A call, a read from another element or
a second writable capture gets a compile error.

Before the assignment, you can name intermediate 'u32' results with
'let'. Each initializer runs once per active iteration and can use
earlier bindings. The compiler tracks the range of each result, so
'let byte = input[i] & 255' makes 'byte * byte' safe. Use 'let bias: u32 = 3'
or 'let bias = 3_u32' for a literal. Mutable locals, branches and
additional stores are outside this subset. A reduction still needs
its single update.

For addition, subtraction and multiplication the compiler checks the range
over the whole array. If it cannot prove the result fits in 'u32', it
rejects the expression. Use '#wrap' on the operator when wrapping is
intended. The form '100 + 3 * cast(u32, i)' with literal coefficients uses
a shared kernel and checks the requested range at run time.

Linking the 'Gpu' module installs a hardware provider. A program without it
can still compile and handle 'Swag.ParallelComputeUnavailable'. A range
outside the array or a result that overflows the shared kernel reports
'Swag.ParallelComputeRangeError'. Device errors propagate to the caller.
Use '#cpu' to run the native loop regardless of any placement profile.

This example runs without the provider. The caller chooses to retry on
the CPU when the provider is absent.
*/
#test
{
    var values: [8] u32
    expect parallel for #gpu |ref values| i in 0 { values[i] = cast(u32, i) * cast(u32, i) + 1 }
    catch parallel for #gpu |ref values| i in 2 to 6
    {
        values[i] = cast(u32, i) * cast(u32, i) + 1
    }
        as error
    {
        Swag.require(error is Swag.ParallelComputeUnavailable)
        parallel for #cpu |ref values| i in 2 to 6
        {
            values[i] = cast(u32, i) * cast(u32, i) + 1
        }
    }

    Swag.require(values[1] == 0 and values[2] == 5)
    Swag.require(values[6] == 37 and values[7] == 0)
}

/**
# Transforming an Input on the GPU

The two captures can appear in either order. The runtime checks that both
arrays cover the requested range and that the input and output ranges are
disjoint. A shorter input or overlapping views raise
'Swag.ParallelComputeRangeError' before the provider runs. Only the selected
part of each array is passed to the device.

A transform can also capture one 'u32' by value. List its name alongside
the two arrays, or use a named capture such as 'mask = nextMask()'.
The host evaluates that initializer once. The compiler checks arithmetic
for the whole range of 'u32' values that the parameter can carry.
*/
#test
{
    var input:  [4] u32 = [12, 24, 36, 48]
    var output: [6] u32

    let mask = 255_u32
    catch parallel for #gpu |const input, ref output, mask| i in 1 until 4
    {
        output[i] = input[i] ^ mask
    }
        as error
    {
        Swag.require(error is Swag.ParallelComputeUnavailable)
        parallel for #cpu |const input, ref output, mask| i in 1 until 4
        {
            output[i] = input[i] ^ mask
        }
    }

    Swag.require(output[0] == 0 and output[1] == 231)
    Swag.require(output[3] == 207 and output[4] == 0)
}

/**
# Combining Two Inputs

For a numeric range, capture a second 'const' input in place of the scalar.
Each input must be a fixed array of 'u32'. Use the same loop index for
both reads and the write. The two inputs can share storage, including
two names for the same array. Neither input may overlap the part of the
destination being written. The compiler checks the same arithmetic
bounds as for a single input.
*/
#test
{
    var a: [4] u32 = [1, 2, 3, 4]
    var b: [4] u32 = [5, 6, 7, 8]
    var output: [4] u32
    catch parallel for #gpu |const a, const b, ref output| i in 1 until 4
    {
        let low = a[i] & 255
        output[i] = low | ((b[i] & 255) * 256)
    }
    as error
    {
        Swag.require(error is Swag.ParallelComputeUnavailable)
        parallel for #cpu |const a, const b, ref output| i in 1 until 4
        {
            let low = a[i] & 255
            output[i] = low | ((b[i] & 255) * 256)
        }
    }

    Swag.require(output[0] == 0 and output[1] == 0x0602 and output[3] == 0x0804)
}

/**
# A Signed Integer Map

A forced '#gpu' range can read one or two fixed 's32' arrays and write a separate
's32' output array. Each access uses the loop index. The inputs may share storage.
Use '&', '^' or '|', or mark each addition, subtraction and multiplication with
'#wrap' to compute modulo 2³². For example, 'output[i] = input[i] + #wrap bias'
uses a captured 's32' value as the bias. Signed literals and immutable local constants
are also available. Write 'let bias: s32 = -7' or 'let bias = -7_s32'. For two inputs,
use the second array in place of the scalar. Unqualified signed maps stay on CPU.
*/

/**
# Calling a Pure Helper from a GPU Loop

A forced unsigned range or grid map can call a function declared in the same file,
such as 'func masked(value, mask: u32)->u32 => value & mask'. Pass one or two
positional 'u32' arguments. The helper returns 'u32' from a single expression
using literals, parameters and the same checked or wrapped operators as the loop.
Scalar 'f32' range and rectangular maps can likewise call a helper taking and returning
'f32'. Apply '#[Swag.StrictFloat]' to the helper when it adds, subtracts or multiplies.
The arguments are evaluated once in order. A helper can call another eligible helper in the
same file. A kernel accepts up to four active helper bodies and 16 calls in total. Recursion is
rejected. A block body can initialize up to eight
immutable scalar 'let' bindings before one return. Each initializer can read the
parameters and earlier bindings. Initializers and the return expression share a
32-node expression limit per helper body.
*/

/**
# A Fixed-Size SIMD Map

Use fixed arrays of 'Core.Math.Simd.U32x2', 'U32x3' or 'U32x4' for the source and
destination. These aliases use '#simd [2] u32', '#simd [3] u32' and '#simd [4] u32'
and occupy eight, twelve or sixteen bytes per element. For three lanes, the GPU
addresses each component at its four-byte offset, including in adjacent elements.
The active range is limited to 'U32.Max / 3' elements for that layout. Both arrays use the same lane count and
their active parts must be disjoint. A forced GPU body can copy 'input[i]' or combine
its lanes with '&', '^' and '|', using an optional immutable vector mask.

Capture the mask as 'const mask' or by value with the same list on CPU and
GPU. A value expression initializes its immutable snapshot once before the
turns start. Each turn still writes only 'output[i]'.

'Core.Math.Simd.F32x2', 'F32x3' and 'F32x4' work with the same direct reads and writes for copy,
addition, subtraction and multiplication. Use 'Swag.StrictFloat' when comparing
a native result with the strict GPU result. The provider needs rounding-to-nearest,
denormal handling and signed-zero, infinity and NaN preservation.
*/

/**
# Transforming Floating-Point Values

For a numeric range, '#gpu' also accepts fixed arrays of 'f32'. Read 'input[i]'
and write 'output[i]'. Capture one optional 'f32' by value or a second 'const'
array of 'f32' read at the same index. The two inputs can share storage. The active
parts of both inputs must be disjoint from the destination. Use addition,
subtraction, multiplication, floating-point literals and simple
'let' bindings. For a literal binding, write 'let bias = 1.0_f32' or
'let bias: f32 = 1.0'. The arrays follow the same bounds and overlap
rules as the integer transform.

The device rounds each operation separately to nearest with ties to even.
It must preserve subnormals, signed zeros, infinities and NaNs. A device
missing any of these controls rejects the shader. The sign and payload
of a NaN result can differ. Use '#[Swag.StrictFloat]' on the surrounding
function to keep the same operation order in native code.
*/
#[Swag.StrictFloat]
private func checkFloatTransform()
{
    var input: [3] f32 = [1.0, 3.0, 5.0]
    var output: [3] f32
    let scale = 0.5_f32
    catch parallel for #gpu |const input, ref output, scale| i in 3
    {
        let product = input[i] * scale
        output[i] = product + 1.0
    }
    as error
    {
        Swag.require(error is Swag.ParallelComputeUnavailable)
        parallel for #cpu |const input, ref output, scale| i in 3
        {
            let product = input[i] * scale
            output[i] = product + 1.0
        }
    }

    Swag.require(output[0] == 1.5 and output[2] == 3.5)
}

#test
{
    checkFloatTransform()
}

/**
# Capturing the Surrounding Scope

'ref name' captures the variable itself, so the body reads and writes the
original storage; a bare name captures a copy of its value. Independent
destinations -- one array element per index, one row per index -- need no
synchronization, because no two iterations touch the same storage.
*/
#test
{
    let factor = 3_u64
    var values: [8] u64

    parallel for |ref values, factor| index in 8
    {
        values[index] = index * factor
    }

    Swag.require(values[7] == 21)
}

/**
# Without an Index

Like an ordinary 'for', the loop names its index only when the body reads it:
'parallel for |...| 8' runs eight iterations that do not need to know which
one they are. When the last capture has an initializer, parenthesize a bitwise
OR in the count or write '_ in' before the count to mark where it begins.
*/
#test
{
    var total: Swag.AtomicValue!{u64}
    let low   = 1_u64
    let high  = 2_u64

    parallel for |ref total, step = (low | high)| 8
    {
        total.add(step)
    }

    Swag.require(total.load() == 24)
}

/**
# Ranges

The range is written like a 'for' range: a count, 'a until b' for a half-open
range, or 'a to b' when the upper bound belongs to it. A range that is empty
runs no iteration at all.
*/
#test
{
    var visited: [10] bool

    parallel for |ref visited| index in 2 until 5
    {
        visited[index] = true
    }

    parallel for |ref visited| index in 7 to 8
    {
        visited[index] = true
    }

    Swag.require(not visited[1] and visited[2] and visited[4] and not visited[5])
    Swag.require(visited[7] and visited[8] and not visited[9])
}

/**
# What the Body May Do

The body of one index is an ordinary block: it can declare, branch, loop, and
'continue' to the next index. Early exit requires a failure, described below. A 'break'
that would leave the loop, and a 'return' that would leave the enclosing
function, are rejected, because either one would skip indices the statement
promises to run while other partitions keep going.

Compute the answer into captured storage and act on it after the loop.
*/
#test
{
    var found: [32] bool

    parallel for |ref found| index in 32
    {
        if index & 1
        {
            continue
        }

        found[index] = true
    }

    var count = 0
    for index in 32 where found[index]
    {
        count += 1
    }

    Swag.require(count == 16)
}

/**
# Failures

Prefix the statement with 'try', 'catch', or 'expect' when its body can fail.
The body can then call fallible functions or raise an error with 'fail'.
'try parallel for' propagates an error from a fallible enclosing function;
'catch parallel for' handles it, and 'expect parallel for' checks for success.
The ordinary error-management block forms also apply around these statements.

A failing partition stops its remaining iterations. Other partitions finish,
and the loop joins all accepted work before reporting the first error published
to the runtime. Several partitions can fail: which error wins is unspecified.
An empty loop succeeds. A successful loop has executed every index exactly once.

Failure does not roll back writes already made. Some iterations may finish after
another fails, and some may never run. The runtime copies the selected error
before a worker reuses its error storage, then raises it on the caller after the
join. Errors must support copying and destruction on those threads, and their
borrowed fields must remain valid. Capture race freedom is still not checked.
*/

struct ParallelInputError
{
    index: u64
}

#test
{
    var values:       [8] u64
    var errorOutcome: Swag.Error
    catch parallel for |ref values| index in 8
    {
        if index == 3
        {
            fail ParallelInputError{index}
        }

        values[index] = index + 1
    } into errorOutcome

    let error = errorOutcome.value()
    Swag.require(error != null and (error is ParallelInputError))
    Swag.require(values[3] == 0)

    expect parallel for |ref values| index in 8
    {
        values[index] = index + 1
    }

    Swag.require(values[7] == 8)
}

/**
# Cancellation

A request to stop the work that runs the loop -- a cancelled [[Swag.Task]], a
cancelled [[Swag.TaskGroup]] -- reaches every partition: [[Swag.isCancelled]]
answers for the loop's body as it does for the code around it. The request does
not stop the loop by itself. A body that asks can skip its remaining work; the
loop still runs every index and joins every partition.
*/
#test
{
    var task: Swag.Task!{u64}
    task.submit(func||()->u64
    {
        // The loop starts after the parent requests cancellation, regardless of scheduling order.
        while not Swag.isCancelled() {}

        var skipped: Swag.AtomicValue!{u64}
        parallel for |ref skipped| 8
        {
            if Swag.isCancelled()
            {
                skipped.add(1)
            }
        }

        return skipped.load()
    })

    task.cancel()
    let skipped = expect task.take()
    Swag.require(skipped == 8)
}

/**
# Shared Results

An accumulator every index writes is shared storage, so it goes through
[[Swag.AtomicValue]] rather than an ordinary variable.
*/
#test
{
    var total: Swag.AtomicValue!{u64}

    parallel for |ref total| index in 100
    {
        total.add(index)
    }

    Swag.require(total.load() == 4950)
}

/**
# Reductions

'reduce name with operator' in the captures gives each partition its own part of an integer
variable. Each partition joins its result to the original variable. For '+', '&', '|' or '^',
the body writes 'name operator= value'. A part has the values of some of the indices, and
reading it would show how the runtime shares the range. The order of the parts changes nothing.
A partition that fails joins nothing.

Write 'with | |' to join with '|' in the last capture.
*/
#test
{
    var sum = 0_u64
    var set = 0_u32

    parallel for |reduce sum with +, reduce set with | | index in 100
    {
        sum += index
        set |= cast(u32, 1) << cast(u32, index % 4)
    }

    Swag.require(sum == 4950 and set == 0b1111)
}

/**
For a numeric range, '#gpu' accepts one 'u32' sum and one fixed array of
'u32' captured with 'const'. The only statement is 'sum += input[i]'.
Use the loop index directly. Other operators, '#wrap', a second reduction
or a separate write are compile errors on this target.

An empty range leaves the sum alone. Otherwise, the provider sums the
selected elements, then the runtime adds the initial value once. A sum
above 'Swag.U32.Max' or an input range overlapping the result raises
'Swag.ParallelComputeRangeError'. The result changes only on success.

This example handles a missing device explicitly. The same loop runs on
the CPU without requiring a device or a GPU module.
*/
#test
{
    var input: [4] u32 = [1, 2, 3, 4]
    var sum = 5_u32
    catch parallel for #gpu |const input, reduce sum with +| i in 1 until 4
    {
        sum += input[i]
    }
    as error
    {
        Swag.require(error is Swag.ParallelComputeUnavailable and sum == 5)
        parallel for #cpu |const input, reduce sum with +| i in 1 until 4
        {
            sum += input[i]
        }
    }

    Swag.require(sum == 14)
}

/**
# Minimum and Maximum

With a 'u32' variable, write 'reduce low with min' and update it using
'low = Swag.min(low, value)'. Use 'max' and 'Swag.max' for the largest
value. The partial result may appear only as the first argument of that
intrinsic. A function with the same short name cannot replace it.

Each CPU partition starts at 'Swag.U32.Max' for a minimum or zero for a
maximum. Successful partitions merge atomically. The original value
participates, equal values give the same result, and an empty range
leaves the variable untouched.

With '#gpu', use a numeric range, one reduction and one 'const' array
of 'u32'. Use 'input[i]' as the second argument. The device result
combines with the original value only on success.
*/
#test
{
    var input: [5] u32 = [9, 3, 5, 3, 8]
    var low = Swag.U32.Max
    var high = 7_u32
    parallel for |const input, reduce low with min, reduce high with max| i in 1 until 4
    {
        low = Swag.min(low, input[i])
        high = Swag.max(high, input[i])
    }

    Swag.require(low == 3 and high == 7)
    expect parallel for #gpu |const input, reduce high with max| i in 0
    {
        high = Swag.max(high, input[i])
    }

    Swag.require(high == 7)
}

/**
# Parts and Orders

'Swag.partsOf' splits a slice into parts of the same size, one for each index.
Its last part takes what is left, and a third argument gives the first part a
smaller size of its own.
'Swag.tilesOf' does the same with tiles or columns of rows, whose rows are
'tile[y]', and 'tiles.runs(count)' cuts these tiles in a given number of runs.
'Swag.lanesOf' cuts whole rows in a given number of lanes, which the
tasks of a group can also take one by one. 'Swag.Partition' copies a table of indices and fails when one of them comes
twice, so that each index of the loop has an element of its own in any order.
'Swag.rectsOf' does the same with a table of rectangles, and gives the rows of
each one.
'Swag.splitAt' cuts a slice in two at a position, so that a loop can write one
side and read the other.
In a file with 'Swag.StrictSafety', the compiler accepts both, where it refuses
an index that it cannot tell from the one of another partition.
*/
#test
{
    var pixels: [12] u32
    let rows = Swag.partsOf(pixels, 4)
    parallel for |rows| index in rows.count()
    {
        for ref pixel in rows[index]
        {
            deref pixel = cast(u32, index)
        }
    }

    Swag.require(pixels[3] == 0 and pixels[4] == 1 and pixels[11] == 2)

    // Two columns of 2 elements, on the 3 rows.
    let columns = Swag.tilesOf(pixels, 4, 2, 3)
    parallel for |columns| index in columns.count()
    {
        let column = columns[index]
        for y in column.count()
        {
            column[y][0] = cast(u32, index + 10)
        }
    }

    Swag.require(pixels[0] == 10 and pixels[2] == 11 and pixels[10] == 11)

    // Two runs of tiles of 1 row: the first one has the rows 0 and 1.
    let runs = Swag.tilesOf(pixels, 4, 4, 1).runs(2)
    parallel for |runs| index in runs.count()
    {
        let run = runs[index]
        for i in run.count()
        {
            run[i][0][0] = cast(u32, run.first() + i + 20)
        }
    }

    Swag.require(pixels[0] == 20 and pixels[4] == 21 and pixels[8] == 22)

    // Two lanes of rows of 4 elements: one has 2 rows, the other one 1 row.
    var lanes = Swag.lanesOf(pixels, 4, 2)
    scope
    {
        var group: Swag.TaskGroup
        for _ in lanes.count()
        {
            let lane = lanes.take()
            group.spawn(func|lane|() { lane[0] = cast(u32, lane.count) })
        }
    }

    Swag.require(pixels[0] == 8 and pixels[8] == 4)

    // The second row, from the first one.
    let cut    = Swag.splitAt(pixels, 4)
    let before = cut.before
    let after  = Swag.partsOf(cut.after[until 4], 1)
    parallel for |before, after| index in after.count()
    {
        let part = after[index]
        part[0] = before[index] + 1
    }

    Swag.require(pixels[4] == pixels[0] + 1 and pixels[7] == pixels[3] + 1)

    var places: [3] u32
    let order = expect Swag.Partition.from([2, 0, 1])
    parallel for |ref places, const order| index in order.count()
    {
        places[order[index]] = cast(u32, index)
    }

    Swag.require(places[2] == 0 and places[0] == 1)
}

/**
# A Value Made Once

'Swag.Once' holds a value that a closure makes at its first use. The other threads that ask for it meanwhile
wait, and nothing changes it after, so that each thread reads it without a lock.
*/
#test
{
    var squares: Swag.Once!{#type [16] u64}
    var sum:     u64
    parallel for |ref squares, reduce sum with +| index in 16_u64
    {
        let table = squares.get(func()->[16] u64
        {
            var result: [16] u64
            for i in result.count
            {
                result[i] = i * i
            }

            return result
        })
        sum += (deref table)[index]
    }

    Swag.require(sum == 1240)
}

/**
# What Is Worth Distributing

Submitting a partition is not free: the runtime publishes it, a worker claims
it, and the caller observes it finish. Below a few microseconds of work per
partition, that cost is larger than the work itself.

'parallel for' protects itself from this. It samples what the body really costs
and keeps a short range whole on the calling thread, so a loop over a handful of
cheap iterations is not slower than the ordinary 'for' it replaces. Work
submitted by hand has no such protection: a [[Swag.Task]] or a
[[Swag.TaskGroup]] child carrying a fraction of a microsecond costs more to
schedule than to run.

The break-even point depends on the machine and the loop body. Measure it by
running the same range with one worker and several workers while varying the
work in each iteration. Include a short range to expose the scheduling cost
and a longer range to see when additional workers help.

# Nesting

A 'parallel for' inside another one is allowed, and it does not multiply the
machine's execution resources: one process has one worker pool, so the inner
statement partitions across the workers the outer one is already using. What it
costs is publishing partitions that mostly end up running on the thread that
submitted them.

Prefer one flat range when both shapes express the same computation. Reach for
the nested one when the inner extent is only known inside the outer body.
*/

/**
> NOTE:
> The number of partitions is not part of the contract, and neither is the
> thread a given index runs on. During compile-time execution, the whole range
> runs on the calling thread. Native execution starts the pool on demand;
> with fewer than two workers, the range also runs on the calling thread.
*/
