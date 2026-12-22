#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

impl Timeline
{
    mtd paintFlows(painter: *Painter, plot: Math.Rectangle)
    {
        if .thumbnail
        {
            return
        }

        let ink       = .themeColors().arc
        let tipLength = 1.75 * .themeMetrics().action_Gap
        for outgoing in [false, true]
        {
            var id = .document.firstFlow(.selection, outgoing)

            // Bound the overlay for captures that fan out from one event to many.
            for 32 where id != NoIndex
            {
                let link        = ref .document.flows.links[id]
                let source      = .flowAnchor(plot, link.source, atEnd: true)
                let destination = .flowAnchor(plot, link.destination, atEnd: false)
                if source.visible and destination.visible
                {
                    let beginPoint = source.point
                    let endPoint   = destination.point
                    let dx         = endPoint.x - beginPoint.x
                    let dy         = endPoint.y - beginPoint.y
                    let distance   = Math.sqrt(dx * dx + dy * dy)
                    if distance > tipLength
                    {
                        let headX = dx * tipLength / distance
                        let headY = dy * tipLength / distance
                        let baseX = endPoint.x - headX
                        let baseY = endPoint.y - headY
                        painter.drawLine(beginPoint.x, beginPoint.y, endPoint.x, endPoint.y, ink, 1.5)
                        painter.drawLine(baseX + headY * 0.5, baseY - headX * 0.5, endPoint.x, endPoint.y, ink, 1.5)
                        painter.drawLine(baseX - headY * 0.5, baseY + headX * 0.5, endPoint.x, endPoint.y, ink, 1.5)
                    }
                }

                id = outgoing ? link.nextOutgoing : link.nextIncoming
            }
        }
    }

    private mtd flowAnchor(plot: Math.Rectangle, location: Location, atEnd: bool)->{point: Math.Point, visible: bool}
    {
        if not .document.contains(location)
        {
            return {Math.Point{}, false}
        }

        let event   = .document.event(location)
        let display = ref .tracks[location.track]
        let time    = atEnd ? event.end : event.start
        if not display.shown or
           (event.row and not display.expanded) or
           time < .start or
           time > .start + .span
        {
            return {Math.Point{}, false}
        }

        let index = display.firstRow + event.row
        let row   = .rows[index]
        let y     = .rowTop(plot, index)
        let band  = .eventBand(row, y)
        let point = Math.Point{.xAt(plot, time), band.top + band.height * 0.5}
        let area  = .rowsArea(plot, display.pinned)
        if point.y < area.y or point.y >= area.bottom()
        {
            return {Math.Point{}, false}
        }

        return {point, true}
    }
}
