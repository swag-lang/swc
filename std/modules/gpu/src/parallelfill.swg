#global internal

using Core, Core.Math.Simd

private struct ParallelFillPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
    base:   u32
    factor: u32
}

#[Swag.Shader.Compute(64)]
private func parallelFillShader(push: ParallelFillPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] = push.base + push.factor * (push.first + index)
    }
}

// The runtime has already checked bounds and integer arithmetic. Copy back only after completion.
func parallelFillOn(device: IDevice, values: [..] u32, first, base, factor: u32) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelFillWithContext(ref compute, values, first, base, factor)
}

func parallelFillWithContext(compute: *ComputeContext, values: [..] u32, first, base, factor: u32) fail
    where waits
{
    let count = cast(u32, values.count)
    let bind = func|count, first, base, factor|(target: Canvas.Elements!{u32})->ParallelFillPush
    {
        return {target, count, first, base, factor}
    }

    try compute.dispatchWriteBytes(Swag.Shader.of!{ParallelFillPush}(parallelFillShader), Slice.asMutableBytes(values), bind, count)
}

func parallelFillHardware(values: [..] u32, first, base, factor: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelFillOn(device, values, first, base, factor)
}

private struct ParallelKernelPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
}

func parallelKernelOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32, first: u32) fail
    where waits
{
    let count = cast(u32, values.count)
    let bind = func|count, first|(target: Canvas.Elements!{u32})->ParallelKernelPush => {target, count, first}

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchBuffer(kernel, values, bind, count)
}

func parallelKernelHardware(kernel: *const Swag.Shader.Code, values: [..] u32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelKernelOn(device, kernel, values, first)
}

private struct ParallelTransformPush!{T}
{
    values: Canvas.Elements!{T}
    count:  u32
    first:  u32
    source: Canvas.ConstElements!{T}
}

private struct ParallelTransformScalarPush!{T}
{
    values: Canvas.Elements!{T}
    count:  u32
    first:  u32
    source: Canvas.ConstElements!{T}
    scalar: T
}

private func parallelTransformTyped!{T}(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] T,
                                       source: [..] const T, first: u32, scalar: T) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelTransformWithContext(ref compute, kernel, values, source, first, scalar)
}

func parallelTransformWithContext!{T}(compute: *ComputeContext, kernel: *const Swag.Shader.Code, values: [..] T,
                                     source: [..] const T, first: u32, scalar: T) fail
    where waits
{
    let count = cast(u32, values.count)
    if kernel.constantSize == #sizeof(ParallelTransformPush!{T})
    {
        let bind = func|count, first|(source: Canvas.ConstElements!{T}, target: Canvas.Elements!{T})->ParallelTransformPush!{T}
        {
            return {target, count, first, source}
        }

        try compute.dispatchTransform(kernel, source, values, bind, count)
        return
    }

    let bind = func|count, first, ref scalar|(source: Canvas.ConstElements!{T}, target: Canvas.Elements!{T})->ParallelTransformScalarPush!{T}
    {
        return {target, count, first, source, scalar}
    }

    try compute.dispatchTransform(kernel, source, values, bind, count)
}

func parallelTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32,
                         source: [..] const u32, first: u32, scalar: u32 = 0) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelTransformHardware(kernel: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32, first, scalar: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelTransformOn(device, kernel, values, source, first, scalar)
}

func parallelFloatTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] f32,
                              source: [..] const f32, first: u32, scalar: f32) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelFloatTransformHardware(kernel: *const Swag.Shader.Code, values: [..] f32,
                                    source: [..] const f32, first: u32, scalar: f32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelFloatTransformOn(device, kernel, values, source, first, scalar)
}

func parallelSignedTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] s32,
                              source: [..] const s32, first: u32, scalar: s32) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelSignedTransformHardware(kernel: *const Swag.Shader.Code, values: [..] s32,
                                    source: [..] const s32, first: u32, scalar: s32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelSignedTransformOn(device, kernel, values, source, first, scalar)
}

func parallelU32x2TransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] Math.Simd.U32x2,
                              source: [..] const Math.Simd.U32x2, first: u32, scalar: Math.Simd.U32x2) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelU32x2TransformHardware(kernel: *const Swag.Shader.Code, values: [..] Math.Simd.U32x2,
                                    source: [..] const Math.Simd.U32x2, first: u32, scalar: Math.Simd.U32x2) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelU32x2TransformOn(device, kernel, values, source, first, scalar)
}

func parallelF32x2TransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] Math.Simd.F32x2,
                              source: [..] const Math.Simd.F32x2, first: u32, scalar: Math.Simd.F32x2) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelF32x2TransformHardware(kernel: *const Swag.Shader.Code, values: [..] Math.Simd.F32x2,
                                    source: [..] const Math.Simd.F32x2, first: u32, scalar: Math.Simd.F32x2) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelF32x2TransformOn(device, kernel, values, source, first, scalar)
}

func parallelU32x3TransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] Math.Simd.U32x3,
                              source: [..] const Math.Simd.U32x3, first: u32, scalar: Math.Simd.U32x3) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelU32x3TransformHardware(kernel: *const Swag.Shader.Code, values: [..] Math.Simd.U32x3,
                                    source: [..] const Math.Simd.U32x3, first: u32, scalar: Math.Simd.U32x3) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelU32x3TransformOn(device, kernel, values, source, first, scalar)
}

func parallelF32x3TransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] Math.Simd.F32x3,
                              source: [..] const Math.Simd.F32x3, first: u32, scalar: Math.Simd.F32x3) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelF32x3TransformHardware(kernel: *const Swag.Shader.Code, values: [..] Math.Simd.F32x3,
                                    source: [..] const Math.Simd.F32x3, first: u32, scalar: Math.Simd.F32x3) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelF32x3TransformOn(device, kernel, values, source, first, scalar)
}

func parallelU32x4TransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] Math.Simd.U32x4,
                              source: [..] const Math.Simd.U32x4, first: u32, scalar: Math.Simd.U32x4) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelU32x4TransformHardware(kernel: *const Swag.Shader.Code, values: [..] Math.Simd.U32x4,
                                    source: [..] const Math.Simd.U32x4, first: u32, scalar: Math.Simd.U32x4) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelU32x4TransformOn(device, kernel, values, source, first, scalar)
}

func parallelF32x4TransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] Math.Simd.F32x4,
                              source: [..] const Math.Simd.F32x4, first: u32, scalar: Math.Simd.F32x4) fail
    where waits
{
    try parallelTransformTyped(device, kernel, values, source, first, scalar)
}

func parallelF32x4TransformHardware(kernel: *const Swag.Shader.Code, values: [..] Math.Simd.F32x4,
                                    source: [..] const Math.Simd.F32x4, first: u32, scalar: Math.Simd.F32x4) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelF32x4TransformOn(device, kernel, values, source, first, scalar)
}

private struct ParallelBinaryTransformPush!{T}
{
    values: Canvas.Elements!{T}
    count:  u32
    first:  u32
    left:   Canvas.ConstElements!{T}
    right:  Canvas.ConstElements!{T}
}

func parallelBinaryTransformOn!{T}(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] T,
                                   left, right: [..] const T, first: u32) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelBinaryTransformWithContext(ref compute, kernel, values, left, right, first)
}

func parallelBinaryTransformWithContext!{T}(compute: *ComputeContext, kernel: *const Swag.Shader.Code, values: [..] T,
                                            left, right: [..] const T, first: u32) fail
    where waits
{
    let count = cast(u32, values.count)
    let bind = func|count, first|(left, right: Canvas.ConstElements!{T}, target: Canvas.Elements!{T})->ParallelBinaryTransformPush!{T}
    {
        return {target, count, first, left, right}
    }

    try compute.dispatchTransform(kernel, left, right, values, bind, count)
}

func parallelBinaryTransformHardware(kernel: *const Swag.Shader.Code, values: [..] u32,
                                     left, right: [..] const u32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelBinaryTransformOn(device, kernel, values, left, right, first)
}

func parallelFloatBinaryTransformHardware(kernel: *const Swag.Shader.Code, values: [..] f32,
                                          left, right: [..] const f32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelBinaryTransformOn(device, kernel, values, left, right, first)
}

func parallelSignedBinaryTransformHardware(kernel: *const Swag.Shader.Code, values: [..] s32,
                                          left, right: [..] const s32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelBinaryTransformOn(device, kernel, values, left, right, first)
}

private struct ParallelGridPush
{
    values: Canvas.Elements!{u32}
    width:  u32
    height: u32
}

func parallelGridOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32, width, height: u32) fail
    where waits
{
    let bind = func|width, height|(target: Canvas.Elements!{u32})->ParallelGridPush => {target, width, height}
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchBuffer(kernel, values, bind, width, height)
}

func parallelGridHardware(kernel: *const Swag.Shader.Code, values: [..] u32, width, height: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelGridOn(device, kernel, values, width, height)
}

private struct ParallelVolumePush
{
    values: Canvas.Elements!{u32}
    width:  u32
    height: u32
    depth:  u32
}

func parallelVolumeOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32, width, height, depth: u32) fail
    where waits
{
    let bind = func|width, height, depth|(target: Canvas.Elements!{u32})->ParallelVolumePush => {target, width, height, depth}
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchBuffer(kernel, values, bind, width, height, depth)
}

func parallelVolumeHardware(kernel: *const Swag.Shader.Code, values: [..] u32, width, height, depth: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelVolumeOn(device, kernel, values, width, height, depth)
}

private struct ParallelVolumeTransformPush!{T}
{
    values: Canvas.Elements!{T}
    width, height, depth: u32
    source: Canvas.ConstElements!{T}
}

private struct ParallelVolumeTransformScalarPush!{T}
{
    values: Canvas.Elements!{T}
    width, height, depth: u32
    source: Canvas.ConstElements!{T}
    scalar: T
}

func parallelVolumeTransformOn!{T}(device: IDevice, kernel: *const Swag.Shader.Code, result: [..] T, source: [..] const T,
                                   width, height, depth: u32, scalar: T) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelVolumeTransformWithContext(ref compute, kernel, result, source, width, height, depth, scalar)
}

func parallelVolumeTransformWithContext!{T}(compute: *ComputeContext, kernel: *const Swag.Shader.Code, result: [..] T,
                                           source: [..] const T, width, height, depth: u32, scalar: T) fail
    where waits
{
    if kernel.constantSize == #sizeof(ParallelVolumeTransformPush!{T})
    {
        let bind = func|width, height, depth|(input: Canvas.ConstElements!{T}, output: Canvas.Elements!{T})->ParallelVolumeTransformPush!{T}
        {
            return {output, width, height, depth, input}
        }
        try compute.dispatchTransform(kernel, source, result, bind, width, height, depth)
        return
    }

    let bind = func|width, height, depth, scalar|(input: Canvas.ConstElements!{T}, output: Canvas.Elements!{T})->ParallelVolumeTransformScalarPush!{T}
    {
        return {output, width, height, depth, input, scalar}
    }
    try compute.dispatchTransform(kernel, source, result, bind, width, height, depth)
}

func parallelVolumeTransformHardware(kernel: *const Swag.Shader.Code, result: [..] u32, source: [..] const u32,
                                     width, height, depth, scalar: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelVolumeTransformOn(device, kernel, result, source, width, height, depth, scalar)
}

func parallelFloatVolumeTransformHardware(kernel: *const Swag.Shader.Code, result: [..] f32, source: [..] const f32,
                                          width, height, depth: u32, scalar: f32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelVolumeTransformOn(device, kernel, result, source, width, height, depth, scalar)
}

private struct ParallelFloatBinaryVolumeTransformPush
{
    values: Canvas.Elements!{f32}
    width, height, depth: u32
    left, right: Canvas.ConstElements!{f32}
}

func parallelFloatBinaryVolumeTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, result: [..] f32,
                                          left, right: [..] const f32, width, height, depth: u32) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelFloatBinaryVolumeWithContext(ref compute, kernel, result, left, right, width, height, depth)
}

func parallelFloatBinaryVolumeWithContext(compute: *ComputeContext, kernel: *const Swag.Shader.Code, result: [..] f32,
                                         left, right: [..] const f32, width, height, depth: u32) fail
    where waits
{
    let bind = func|width, height, depth|(lhs, rhs: Canvas.ConstElements!{f32}, target: Canvas.Elements!{f32})->ParallelFloatBinaryVolumeTransformPush
    {
        return {target, width, height, depth, lhs, rhs}
    }

    try compute.dispatchTransform(kernel, left, right, result, bind, width, height, depth)
}

func parallelFloatBinaryVolumeTransformHardware(kernel: *const Swag.Shader.Code, result: [..] f32, left, right: [..] const f32,
                                                width, height, depth: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelFloatBinaryVolumeTransformOn(device, kernel, result, left, right, width, height, depth)
}

private struct ParallelGridTransformPush!{T}
{
    values: Canvas.Elements!{T}
    width:  u32
    height: u32
    source: Canvas.ConstElements!{T}
}

private struct ParallelGridTransformScalarPush!{T}
{
    values: Canvas.Elements!{T}
    width:  u32
    height: u32
    source: Canvas.ConstElements!{T}
    scalar: T
}

func parallelGridTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32, width, height, scalar: u32) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelGridTransformWithContext(ref compute, kernel, values, source, width, height, scalar)
}

func parallelGridTransformWithContext!{T}(compute: *ComputeContext, kernel: *const Swag.Shader.Code, values: [..] T,
                                      source: [..] const T, width, height: u32, scalar: T) fail
    where waits
{
    if kernel.constantSize == #sizeof(ParallelGridTransformPush!{T})
    {
        let bind = func|width, height|(source: Canvas.ConstElements!{T}, target: Canvas.Elements!{T})->ParallelGridTransformPush!{T}
        {
            return {target, width, height, source}
        }

        try compute.dispatchTransform(kernel, source, values, bind, width, height)
        return
    }

    let bind = func|width, height, scalar|(source: Canvas.ConstElements!{T}, target: Canvas.Elements!{T})->ParallelGridTransformScalarPush!{T}
    {
        return {target, width, height, source, scalar}
    }

    try compute.dispatchTransform(kernel, source, values, bind, width, height)
}

func parallelGridTransformHardware(kernel: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32, width, height, scalar: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelGridTransformOn(device, kernel, values, source, width, height, scalar)
}

private struct ParallelBinaryGridTransformPush!{T}
{
    values: Canvas.Elements!{T}
    width, height: u32
    left, right: Canvas.ConstElements!{T}
}

func parallelBinaryGridTransformOn!{T}(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] T,
                                       left, right: [..] const T, width, height: u32) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelBinaryGridWithContext(ref compute, kernel, values, left, right, width, height)
}

func parallelBinaryGridWithContext!{T}(compute: *ComputeContext, kernel: *const Swag.Shader.Code, values: [..] T,
                                       left, right: [..] const T, width, height: u32) fail
    where waits
{
    let bind = func|width, height|(lhs, rhs: Canvas.ConstElements!{T}, target: Canvas.Elements!{T})->ParallelBinaryGridTransformPush!{T}
    {
        return {target, width, height, lhs, rhs}
    }
    try compute.dispatchTransform(kernel, left, right, values, bind, width, height)
}

func parallelBinaryGridTransformHardware(kernel: *const Swag.Shader.Code, values: [..] u32,
                                         left, right: [..] const u32, width, height: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelBinaryGridTransformOn(device, kernel, values, left, right, width, height)
}

func parallelFloatBinaryGridTransformHardware(kernel: *const Swag.Shader.Code, values: [..] f32,
                                              left, right: [..] const f32, width, height: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelBinaryGridTransformOn(device, kernel, values, left, right, width, height)
}

func parallelFloatGridTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] f32,
                                  source: [..] const f32, width, height: u32, scalar: f32) fail
    where waits
{
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try parallelGridTransformWithContext(ref compute, kernel, values, source, width, height, scalar)
}

func parallelFloatGridTransformHardware(kernel: *const Swag.Shader.Code, values: [..] f32, source: [..] const f32,
                                        width, height: u32, scalar: f32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelFloatGridTransformOn(device, kernel, values, source, width, height, scalar)
}

private const ParallelSumGroup = 64_u32
private groupshared var ParallelSumLow: [ParallelSumGroup] u32
private groupshared var ParallelSumHigh: [ParallelSumGroup] u32

private struct ParallelSumPush
{
    source:   Canvas.ConstElements!{u32}
    partials: Canvas.Elements!{U32x2}
    count:    u32
}

#[Swag.Shader.Compute(ParallelSumGroup)]
private func parallelSumShader(push: ParallelSumPush)
{
    let index = Swag.Shader.globalInvocationId().x
    let lane  = Swag.Shader.localInvocationId().x
    var value = 0_u32
    if index < push.count
    {
        value = push.source[index]
    }

    ParallelSumLow[lane]  = value
    ParallelSumHigh[lane] = 0
    Swag.Shader.workgroupBarrier()

    var offset = ParallelSumGroup / 2
    while offset != 0
    {
        if lane < offset
        {
            let left  = ParallelSumLow[lane]
            let low   = left + #wrap ParallelSumLow[lane + offset]
            let carry = low < left ? 1_u32 : 0_u32
            ParallelSumLow[lane]   = low
            ParallelSumHigh[lane] += ParallelSumHigh[lane + offset] + carry
        }

        Swag.Shader.workgroupBarrier()
        offset /= 2
    }

    if lane == 0
    {
        push.partials[Swag.Shader.workgroupId().x] = [ParallelSumLow[0], ParallelSumHigh[0]]
    }
}

// Adds one host slice exactly using a low word and a carry word per workgroup.
func parallelSumOn(device: IDevice, source: [..] const u32)->u64 fail
    where waits
{
    if source.count == 0
    {
        return 0
    }

    if source.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"The parallel reduction exceeds a 32-bit invocation extent"}
    }

    let count    = cast(u32, source.count)
    let features = device.features()
    let shader   = Swag.Shader.of(parallelSumShader)
    let groups   = try checkComputeDispatch(features, shader, #sizeof(ParallelSumPush), [count, 1, 1])
    discard try computeStorageSize(features, count, #sizeof(u32))
    discard try computeStorageSize(features, groups[0], #sizeof(U32x2))

    let bind = func|count|(input: Canvas.ConstElements!{u32}, output: Canvas.Elements!{U32x2})->ParallelSumPush
    {
        return {input, output, count}
    }

    var partials: Array!{U32x2}
    partials.resize(groups[0])
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchTransform(shader, source, partials.toSlice(), bind, count)

    // At most U32.Max unsigned 32-bit values fit in their unsigned 64-bit total.
    var sum = 0_u64
    for partial in partials
    {
        sum += (cast(u64, partial.y) << 32) | cast(u64, partial.x)
    }
    return sum
}

func parallelSumHardware(source: [..] const u32)->u64 fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    return try parallelSumOn(device, source)
}

#premain
{
    Swag.registerParallelFillProvider(ref parallelFillHardware)
    Swag.registerParallelAutoFillProvider(ref parallelAutoFill, ref parallelAutoFillState)
    Swag.registerParallelKernelProvider(ref parallelKernelHardware)
    Swag.registerParallelTransformProvider(ref parallelTransformHardware)
    Swag.registerParallelAutoTransformProvider(ref parallelAutoTransform, ref parallelAutoTransformState)
    Swag.registerParallelBinaryTransformProvider(ref parallelBinaryTransformHardware)
    Swag.registerParallelFloatBinaryTransformProvider(ref parallelFloatBinaryTransformHardware)
    Swag.registerParallelSignedBinaryTransformProvider(ref parallelSignedBinaryTransformHardware)
    Swag.registerParallelFloatTransformProvider(ref parallelFloatTransformHardware)
    Swag.registerParallelSignedTransformProvider(ref parallelSignedTransformHardware)
    Swag.registerParallelU32x2TransformProvider(ref parallelU32x2TransformHardware)
    Swag.registerParallelF32x2TransformProvider(ref parallelF32x2TransformHardware)
    Swag.registerParallelU32x3TransformProvider(ref parallelU32x3TransformHardware)
    Swag.registerParallelF32x3TransformProvider(ref parallelF32x3TransformHardware)
    Swag.registerParallelU32x4TransformProvider(ref parallelU32x4TransformHardware)
    Swag.registerParallelF32x4TransformProvider(ref parallelF32x4TransformHardware)
    Swag.registerParallelGridProvider(ref parallelGridHardware)
    Swag.registerParallelVolumeProvider(ref parallelVolumeHardware)
    Swag.registerParallelVolumeTransformProvider(ref parallelVolumeTransformHardware)
    Swag.registerParallelFloatVolumeTransformProvider(ref parallelFloatVolumeTransformHardware)
    Swag.registerParallelFloatBinaryVolumeTransformProvider(ref parallelFloatBinaryVolumeTransformHardware)
    Swag.registerParallelGridTransformProvider(ref parallelGridTransformHardware)
    Swag.registerParallelBinaryGridTransformProvider(ref parallelBinaryGridTransformHardware)
    Swag.registerParallelFloatBinaryGridTransformProvider(ref parallelFloatBinaryGridTransformHardware)
    Swag.registerParallelFloatGridTransformProvider(ref parallelFloatGridTransformHardware)
    Swag.registerParallelAutoFloatTransformProvider(ref parallelAutoFloatTransform, ref parallelAutoTransformState)
    Swag.registerParallelAutoGridProvider(ref parallelAutoGridTransform, ref parallelAutoTransformState)
    Swag.registerParallelAutoFloatGridProvider(ref parallelAutoFloatGridTransform, ref parallelAutoTransformState)
    Swag.registerParallelAutoBinaryGridProvider(ref parallelAutoBinaryGrid, ref parallelAutoTransformState)
    Swag.registerParallelAutoFloatBinaryGridProvider(ref parallelAutoFloatBinaryGrid, ref parallelAutoTransformState)
    Swag.registerParallelAutoFloatVolumeProvider(ref parallelAutoFloatVolume, ref parallelAutoTransformState)
    Swag.registerParallelSumProvider(ref parallelSumHardware)
}
