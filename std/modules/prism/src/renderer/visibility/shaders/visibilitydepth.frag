// Writes the depth of a software-rasterized visibility buffer (std.prism.028,
// Prism.VisibilityRaster) into the depth image of a single-sampled scene color, in place of the
// depth copy of the visibility pass: the depth bits of each 64-bit texel, a 32-bit float, bit for
// bit; an empty texel keeps the far plane. Inserted after visibilitydraws.glsl.

PRISM_PUSH_CONSTANTS
{
    uint texels;     // Buffer table entry of the 64-bit visibility buffer.
    uint width;
} pc;

void main()
{
    ivec2 pixel  = ivec2(gl_FragCoord.xy);
    uvec2 stored = prismBuffer(prismVisibilityTexels, pc.texels).texels[uint(pixel.y) * pc.width + uint(pixel.x)];
    gl_FragDepth = stored.y == VisibilityEmpty ? 1.0 : uintBitsToFloat(stored.y);
}
