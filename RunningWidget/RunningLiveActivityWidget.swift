import ActivityKit
import WidgetKit
import SwiftUI

// MARK: - Live Activity Widget
@available(iOS 16.1, *)
struct RunningLiveActivity: Widget {
    let kind: String = "Jorsh.WorkingOut.RunningWidget"

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunningActivityAttributes.self) { context in
            // Lock screen/banner UI
            LockScreenLiveActivityView(context: context)
        } dynamicIsland: { context in
            // Dynamic Island UI
            DynamicIsland {
                // Expanded UI
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Distance", systemImage: context.attributes.presentation.symbol)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(context.state.formattedDistance) \(context.state.distanceUnit)")
                            .font(.title2)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                }
                
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 4) {
                        Label("Pace", systemImage: "speedometer")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(context.state.formattedPace)/\(context.state.distanceUnit)")
                            .font(.title2)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                }
                
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 4) {
                        Text(context.attributes.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Group {
                            if context.state.isPaused {
                                Text(context.state.formattedDuration)
                            } else {
                                Text(context.state.timerReferenceDate, style: .timer)
                            }
                        }
                        .font(.title)
                        .fontWeight(.bold)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                }
                
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        // Progress indicator
                        HStack(spacing: 4) {
                            Image(systemName: context.attributes.presentation.symbol)
                                .foregroundColor(.green)
                            Text(context.attributes.presentation.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        
                        Spacer()
                        
                        // Live indicator
                        HStack(spacing: 4) {
                            Circle()
                                .fill(context.state.isPaused ? .orange : .red)
                                .frame(width: 6, height: 6)
                            Text(context.state.isPaused ? "PAUSED" : "LIVE")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundColor(context.state.isPaused ? .orange : .red)
                        }
                    }
                    .padding(.horizontal)
                }
            } compactLeading: {
                // Compact leading (left side of Dynamic Island)
                Image(systemName: context.attributes.presentation.symbol)
                    .foregroundColor(.green)
            } compactTrailing: {
                // Compact trailing (right side of Dynamic Island)
                Group {
                    if context.state.isPaused {
                        Text(context.state.formattedDuration)
                    } else {
                        Text(context.state.timerReferenceDate, style: .timer)
                    }
                }
                .font(.caption2)
                .fontWeight(.semibold)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: context.state.duration >= 3600 ? 58 : 42, alignment: .trailing)
            } minimal: {
                // Minimal view (when multiple activities are active)
                Image(systemName: context.attributes.presentation.symbol)
                    .foregroundColor(.green)
            }
        }
    }
}

// MARK: - Lock Screen View
@available(iOS 16.1, *)
struct LockScreenLiveActivityView: View {
    let context: ActivityViewContext<RunningActivityAttributes>
    
    var body: some View {
        VStack(spacing: 12) {
            // Header
            HStack {
                Image(systemName: context.attributes.presentation.symbol)
                    .foregroundColor(.green)
                    .font(.title3)
                Text(context.attributes.title)
                    .font(.headline)
                Spacer()
                HStack(spacing: 4) {
                    Circle()
                        .fill(context.state.isPaused ? .orange : .red)
                        .frame(width: 6, height: 6)
                    Text(context.state.isPaused ? "PAUSED" : "LIVE")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(context.state.isPaused ? .orange : .red)
                }
            }
            
            // Main stats
            HStack(spacing: 16) {
                // Distance
                VStack(alignment: .leading, spacing: 4) {
                    Label("Distance", systemImage: "arrow.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(context.state.formattedDistance)
                            .font(.title2)
                            .fontWeight(.bold)
                            .monospacedDigit()
                        Text(context.state.distanceUnit)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                
                // Duration
                VStack(spacing: 4) {
                    Label("Time", systemImage: "clock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if context.state.isPaused {
                        Text(context.state.formattedDuration)
                            .font(.title2)
                            .fontWeight(.bold)
                            .monospacedDigit()
                    } else {
                        Text(context.state.timerReferenceDate, style: .timer)
                            .font(.title2)
                            .fontWeight(.bold)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity)
                
                // Pace
                VStack(alignment: .trailing, spacing: 4) {
                    Label("Pace", systemImage: "speedometer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(context.state.formattedPace)
                            .font(.title2)
                            .fontWeight(.bold)
                            .monospacedDigit()
                        Text("/\(context.state.distanceUnit)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding()
        .activityBackgroundTint(Color.black.opacity(0.3))
        .activitySystemActionForegroundColor(.white)
    }
}

// MARK: - Widget Registration
// Note: Live Activities don't need a WidgetBundle with @main when embedded in the app.
// The ActivityConfiguration is automatically discovered by ActivityKit when
// Activity.request() is called in LiveActivityManager. The widget UI is rendered
// by the system based on this configuration.
