#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for extension in ["upright.tiff", "upright.jxl"]
    {
        let packet = expect orientedCodecPacket(extension)
        let expected = expect Image.decode(extension, packet.toSlice(), {orientationPlacement: .Cpu})
        var reader = expect ImageReader.decode(extension, packet.toSlice(), {orientationPlacement: .Gpu})
        let actual = expect reader.read(0)
        assertDecodedOrientation(ref actual, ref expected)
    }
}
