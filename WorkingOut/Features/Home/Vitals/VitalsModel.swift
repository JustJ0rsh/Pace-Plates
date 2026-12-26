import Foundation
import HealthKit

@MainActor
final class VitalsModel: ObservableObject {
    @Published private(set) var metrics: [VitalMetric] = []

    private let healthKit = HealthKitManager.shared

    private var useImperialUnits: Bool {
        UserDefaults.standard.string(forKey: "measurementSystem") != "metric"
    }

    func loadVitals(for preference: WearableDevicePreference) async {
        let sourceHints = preference.healthSourceNameHints
        var values = VitalMetricValues()

        if let sample = try? await healthKit.latestQuantitySample(for: .restingHeartRate, matchingSourceHints: sourceHints) {
            let value = sample.quantity.doubleValue(for: HKUnit(from: "count/min"))
            values.restingHeartRate = String(format: "%.0f bpm", value)
        } else if let sample = try? await healthKit.latestQuantitySample(for: .heartRate, matchingSourceHints: sourceHints) {
            let value = sample.quantity.doubleValue(for: HKUnit(from: "count/min"))
            values.heartRate = String(format: "%.0f bpm", value)
        }

        if let value = try? await healthKit.todaySum(for: .stepCount, unit: .count()) {
            values.stepsToday = NumberFormatter.localizedString(
                from: NSNumber(value: Int(value)),
                number: .decimal
            )
        }

        if let value = try? await healthKit.todaySum(for: .activeEnergyBurned, unit: .kilocalorie()) {
            values.activeEnergy = String(format: "%.0f kcal", value)
        }

        if let sample = try? await healthKit.latestQuantitySample(for: .heartRateVariabilitySDNN, matchingSourceHints: sourceHints) {
            let value = sample.quantity.doubleValue(for: .secondUnit(with: .milli))
            values.hrv = String(format: "%.0f ms", value)
        }

        if let sample = try? await healthKit.latestQuantitySample(for: .oxygenSaturation, matchingSourceHints: sourceHints) {
            let value = sample.quantity.doubleValue(for: .percent())
            values.spo2 = String(format: "%.0f%%", value * 100)
        }

        if let sample = try? await healthKit.latestQuantitySample(for: .bodyTemperature, matchingSourceHints: sourceHints) {
            let celsius = sample.quantity.doubleValue(for: .degreeCelsius())
            values.bodyTemp = useImperialUnits
                ? String(format: "%.1f °F", celsius * 9 / 5 + 32)
                : String(format: "%.1f °C", celsius)
        }

        if let sample = try? await healthKit.latestQuantitySample(for: .respiratoryRate, matchingSourceHints: sourceHints) {
            let value = sample.quantity.doubleValue(for: .count().unitDivided(by: .minute()))
            values.respiratoryRate = String(format: "%.0f br/min", value)
        }

        if let sample = try? await healthKit.latestQuantitySample(for: .vo2Max, matchingSourceHints: sourceHints) {
            let value = sample.quantity.doubleValue(for: HKUnit(from: "ml/kg*min"))
            values.vo2Max = String(format: "%.1f", value)
        }

        if let breakdown = try? await healthKit.lastNightSleepScoreBreakdown(matchingSourceHints: sourceHints) {
            values.sleepDuration = String(format: "%.1f h", breakdown.sleepDurationSeconds / 3600)
            values.sleepScore = "\(breakdown.totalScore)"
        }

        metrics = VitalMetric.metrics(for: preference, values: values)
    }
}
