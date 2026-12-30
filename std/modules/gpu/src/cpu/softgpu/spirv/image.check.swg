#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

impl Machine
{
    // Checks an image instruction, see imageops.swg. The coordinates of the neighbors that an
    // implicit level of detail reads are those of [[Gpu.SoftGpu.Spirv.Machine.checkQuad]].
    mtd checkImage(mod: *const Module, lane: *Lane, rec: [..] const u32)
        where ends .faults
    {
        let unset    = lane.unset.toSlice()
        let op       = cast(SpvOp, rec[ImgSpvOp])
        let handle   = ref mod.types[rec[ImgImageType]]
        let combined = handle.kind == .SampledImage
        let image    = combined ? ref mod.types[handle.elem] : handle
        let dims     = dimensionComponents(image.imageDim)
        var mask     = anyUnset(unset, rec[ImgImage], combined ? 4 : 2)

        // The coordinate can carry components that the image does not read.
        if rec[ImgCoord] != NoValue
        {
            mask |= anyUnset(unset, rec[ImgCoord], Math.min(rec[ImgCoordWords], dims + (image.imageArrayed != 0 ? 1 : 0)))
            if op == SpvOp.ImageSampleProjImplicitLod or
               op == SpvOp.ImageSampleProjExplicitLod or
               op == SpvOp.ImageSampleProjDrefImplicitLod or
               op == SpvOp.ImageSampleProjDrefExplicitLod
            {
                mask |= unset[rec[ImgCoord] + rec[ImgCoordWords] - 1]
            }
        }

        let single = [rec[ImgDref], rec[ImgComponent], rec[ImgBias], rec[ImgLod], rec[ImgSample], rec[ImgMinLod]]
        for slot in single where slot != NoValue
        {
            mask |= unset[slot]
        }

        if rec[ImgGradX] != NoValue
        {
            mask |= anyUnset(unset, rec[ImgGradX], dims) | anyUnset(unset, rec[ImgGradY], dims)
        }

        let offsets = [rec[ImgOffset], rec[ImgConstOffset]]
        for slot in offsets where slot != NoValue
        {
            mask |= anyUnset(unset, slot, rec[ImgOffsetWords])
        }

        if op != SpvOp.ImageWrite
        {
            fillUnset(unset, rec[ImgDst], rec[ImgDstWords], spread(mask))
            return
        }

        if mask != 0
        {
            .reportUnset(mod, lane, "writes at an address that was never set")
        }
        else if anyUnset(unset, rec[ImgTexel], Math.min(rec[ImgDstWords], imageChannels(image.imageFormat))) != 0
        {
            .reportUnset(mod, lane, "writes a value that was never set to an image")
        }
    }

    // Checks an instruction at `pc` that reads the values of the four lanes of a quad.
    //
    // Its result depends on every lane, and is undefined when one of them took another path.
    mtd checkQuad(mod: *const Module, pc: u32)
        where ends .faults
    {
        if not .quad
        {
            return
        }

        let code = mod.code.toSlice()
        let ins  = cast(Ins, code[pc])
        if ins != Ins.Deriv and ins != Ins.Img
        {
            return
        }

        let derivative = ins == Ins.Deriv
        let size       = derivative ? 4_u32 : ImgLen
        let rec        = code[pc until pc + size]
        var reached = 0_u32
        for ref lane in .lanes where lane.blocked and lane.pc == pc and not lane.killed
        {
            reached += 1
        }

        if reached != 4
        {
            for ref lane in .lanes where lane.blocked and lane.pc == pc and not lane.killed and not lane.helper
            {
                discard .report(mod, lane, .Derivative, "reached by % of the 4 lanes of the quad", reached)
                break
            }
        }

        // One lane without a value leaves the result of the others without one.
        let first      = derivative ? rec[2] : rec[ImgCoord]
        let words      = derivative ? rec[3] : 1
        for i in words
        {
            var mask = 0_u32
            for ref lane in .lanes where lane.blocked and lane.pc == pc and not lane.killed
            {
                mask |= derivative ? lane.unset[first + i] : lane.unset[rec[ImgDst]]
            }

            for ref lane in .lanes where lane.blocked and lane.pc == pc
            {
                if derivative
                {
                    lane.unset[rec[1] + i] = spread(mask)
                }
                else if mask != 0
                {
                    fillUnset(lane.unset.toSlice(), rec[ImgDst], rec[ImgDstWords], NoValue)
                }
            }
        }
    }
}
