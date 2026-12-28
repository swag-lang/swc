#global public

using Core, Core.Math

// Borrows a world-space wetness field from its producer.
//
// It refers to the producer's latest upload and expires when that producer is
// dropped. A zero value contributes no moisture. Water registers its field
// automatically when drawn as a [[Prism.WaterSurface]]. Its current level
// limits the retained wet film to surfaces exposed to air.
#[Swag.Opaque]
struct SurfaceWetnessField
{
    texture:    TextureHandle     // Premultiplied mark height, film coverage, relative live water height and depth.
    descriptor: Descriptor
    domain:     Vector4     // Minimum world XZ followed by reciprocal extent.
    elevation:  f32         // World elevation represented by zero in the red and blue channels.
}

internal impl Renderer
{
    mtd prepareViewWetness(d: *ViewDraw) fail
    {
        if not .wetnessReceivers
        {
            return
        }

        let records = ref .wetnessScratch
        records.clear()
        for ref field in d.request.wetnessFields where field.texture.isValid()
        {
            .appendWetnessField(field, d, records)
        }

        for ref body in d.request.waterBodies
        {
            let field = ref body.simulation.wetness
            if field.texture.isValid()
            {
                .appendWetnessField(field, d, records)
            }
        }

        if records.count
        {
            let count = cast(u32, records.count / 2)
            if records.count != .wetnessLayout.count or
               Memory.compare(records.toSlice().buffer, .wetnessLayout.toSlice().buffer, records.count * #sizeof(Vector4)) != 0
            {
                try .wetnessFields.write(.device, records.toSlice())
                swap(ref .wetnessScratch, ref .wetnessLayout)
            }

            d.wetnessInputs.add(.graph.importBuffer("surface wetness sources", .wetnessFields.buffer))
            d.frame.wetnessSources = [.wetnessFields.descriptor.index, count, .clampEntry.index, 0]
        }
    }

    private mtd appendWetnessField(field: *const SurfaceWetnessField, d: *ViewDraw, records: *Array!{Vector4})
    {
        records.add(field.domain)
        records.add({cast #bit (f32, field.descriptor.index), field.elevation, 0, 0})
        d.wetnessInputs.add(.graph.importTexture("surface wetness field", field.texture, .ShaderRead))
    }
}
