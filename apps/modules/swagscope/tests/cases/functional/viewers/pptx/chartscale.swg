#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// The tick on zero is exactly zero, although 0.3 is not three times 0.1.
#test
{
    let ticks = Pptx.ChartScale{-0.3, 0.3, 0.1}.ticks()
    Swag.require(ticks.count == 7 and ticks[3] == 0 and ticks[0] == -0.3)
    Swag.require(Pptx.ChartPlot.format("0%", ticks[3]).toString() == "0%")
}
