#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

enum ChartStack
{
    None
    Values
    Percent
}

private struct StackSubtotal
{
    positive: f64
    negative: f64
}

struct ChartStackLayout
{
    private totals:  Array!{StackSubtotal}
    private offsets: Array!{StackSubtotal}
    private percent: bool
    maximum:         f64
    minimum:         f64
}

impl ChartStackLayout
{
    // Stacks the columns of one value axis: the primary group, or the group on the secondary axes.
    func create(series: [..] const WorksheetChartSeries, count: u64, mode: ChartStack, secondary = false)->ChartStackLayout
    {
        var result: ChartStackLayout
        if mode == .None
        {
            return result
        }

        result.percent = mode == .Percent
        result.totals.resize(count)
        result.offsets.resize(count)
        for ref item in series where not item.asLine and item.secondary == secondary
        {
            for value, index in item.values where Math.isFinite(value)
            {
                if value < 0
                {
                    result.totals[index].negative += value
                }
                else
                {
                    result.totals[index].positive += value
                }
            }
        }

        for ref subtotal in result.totals
        {
            let weight = result.percent ? subtotal.positive - subtotal.negative : 1
            if weight > 0
            {
                result.minimum = Math.min(result.minimum, subtotal.negative / weight)
                result.maximum = Math.max(result.maximum, subtotal.positive / weight)
            }
        }

        return result
    }

    mtd segment(index: u64, value: f64)->struct {start: f64, end: f64}
    {
        if .totals.isEmpty()
        {
            return {0, value}
        }

        var amount = value
        if .percent
        {
            let weight = .totals[index].positive - .totals[index].negative
            amount = weight > 0 ? amount / weight : 0
        }

        let subtotal = ref .offsets[index]
        if amount < 0
        {
            let start = subtotal.negative
            subtotal.negative += amount
            return {start, subtotal.negative}
        }

        let start = subtotal.positive
        subtotal.positive += amount
        return {start, subtotal.positive}
    }
}
