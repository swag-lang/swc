// Half-float receiver guides stay linear nearby. Compressing only the far range
// extends the guide to 16 million units with relative error below 0.1 percent.
float encodeGuideDepth(float depth)
{
    return depth <= 256.0 ? depth : min(16.0 * sqrt(depth), 65504.0);
}

float decodeGuideDepth(float guide)
{
    return guide <= 256.0 ? guide : guide * guide / 256.0;
}
