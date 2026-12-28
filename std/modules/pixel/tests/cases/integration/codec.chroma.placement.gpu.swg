#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for order in [false, true]
    {
        let bytes = syntheticChromaDds(order)
        let native = expect Image.decode("packed.dds", bytes, {yuvPlacement: .Cpu})
        var reader = expect ImageReader.decode("packed.dds", bytes, {yuvPlacement: .Gpu})
        let actual = expect reader.read(0)
        Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
    }
}
