// What only a device of the machine computes, for the functions that [[Swag.Shader]] marks and those that they call.
//
// The compiler implements these functions. They have no meaning on a processor, where a call to one of them stops the
// program.
#global namespace Swag.Gpu

// Returns the address of the first element of a buffer that a table of descriptors holds.
//
// `set` and `binding` name the table, and are constants. `index` is the place of the buffer in it.
// ```swag
// let lights = Gpu.buffer!{Light}(0, 2, push.lights)
// let first  = lights[0]
// ```
func buffer!{T}(set, binding, index: u32)->[*] T

// Does the same for a buffer that nothing writes while the shader runs, whichever table it is reached through.
//
// A device can then read it once for many invocations, and in another order than the program.
func readBuffer!{T}(set, binding, index: u32)->[*] const T

// Returns the place of the invocation among all those of the dispatch.
func globalInvocationId()->#simd [3] u32

// Returns the place of the invocation in its workgroup.
func localInvocationId()->#simd [3] u32

// Returns the place of the invocation in its workgroup as one number, which grows first along `x`, then `y`, then `z`.
func localInvocationIndex()->u32

// Returns the place of the workgroup in the dispatch.
func workgroupId()->#simd [3] u32

// Returns the number of workgroups of the dispatch in each direction.
func workgroupCount()->#simd [3] u32

// Waits for every invocation of the workgroup to come there. What they wrote before in the memory that they share is then
// seen by all.
func workgroupBarrier()
