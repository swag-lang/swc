// Writes the depth of the G-buffer into the depth image of a single-sampled scene color, in place
// of a depth prepass: the G-buffer draws the same opaque and masked draws with the same jittered
// transform and an invariant position, so the forward pass's test for equality keeps exactly the
// fragments it would keep after a prepass. A stored depth is a 32-bit float on both sides, copied
// bit for bit.

PRISM_PUSH_CONSTANTS
{
    uint depth;     // Depth of the G-buffer.
} pc;

void main()
{
    gl_FragDepth = fetchTexel(pc.depth, ivec2(gl_FragCoord.xy), 0).x;
}
