import Charts
import SwiftUI

struct DailyActivityPoint {
    let date: Date
    let value: Double
}

struct ActivityTrendChart: View {
    let points: [DailyActivityPoint]
    let labelUnit: String
    let xDomain: ClosedRange<Date>
    let yDomain: ClosedRange<Double>
    @Binding var selectedChartDate: Date?
    @Binding var lockedChartDate: Date?

    var body: some View {
        let accent = AppTheme.accentColor
        // Submit two plots for the series instead of creating a mark hierarchy for every day.
        Chart {
            LinePlot(points, x: .value("Date", \.date), y: .value(labelUnit, \.value))
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(accent)

            PointPlot(points, x: .value("Date", \.date), y: .value(labelUnit, \.value))
                .symbol(.circle)
                .symbolSize(40)
                .foregroundStyle(accent)

            if let displayDate = lockedChartDate ?? selectedChartDate,
               let item = points.first(where: { Calendar.current.isDate($0.date, inSameDayAs: displayDate) }) {
                RuleMark(x: .value("Selected", item.date))
                    .foregroundStyle(accent.opacity(0.3))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 5]))

                PointMark(
                    x: .value("Date", item.date),
                    y: .value(labelUnit, item.value)
                )
                .symbol(.circle)
                .symbolSize(100)
                .foregroundStyle(accent)
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.month().day())
            }
        }
        .chartXScale(domain: xDomain)
        .chartYAxis { AxisMarks(position: .leading) }
        .chartPlotStyle { plot in plot.background(.clear) }
        .chartXSelection(value: $selectedChartDate)
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { tap in
                lockedChartDate = proxy.value(atX: tap.location.x, as: Date.self)
            }
            .simultaneously(with: DragGesture().onChanged { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                lockedChartDate = proxy.value(atX: drag.location.x, as: Date.self)
            })
        }
        .id(labelUnit)
        .foregroundColor(AppTheme.textColor)
    }
}
