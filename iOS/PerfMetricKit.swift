//
// PerfMetricKit (iOS)
//
// MetricKit subscriber for physical devices. Summarizes app launch, hang
// responsiveness, scroll hitch ratio, and peak memory metrics to OSLog and
// JSONL files under Caches/Metrics/ without affecting Simulator builds.
//

import Foundation
#if canImport(MetricKit)
import MetricKit
#endif
import os

struct MetricKitPayloadSummary: Codable, Sendable {
    let timeStampBegin: Date
    let timeStampEnd: Date
    let launchFirstDrawMs: Double?
    let launchOptimizedFirstDrawMs: Double?
    let launchResumeMs: Double?
    let hangTimeMs: Double?
    let scrollHitchRatioMsPerS: Double?
    let peakMemoryMB: Double?
    let averageSuspendedMemoryMB: Double?
}

struct MetricKitDiagnosticSummary: Codable, Sendable {
    let timeStampBegin: Date
    let timeStampEnd: Date
    let hangCount: Int
    let crashCount: Int
    let cpuExceptionCount: Int
    let diskWriteExceptionCount: Int
}

final class PerfMetricKit: NSObject, @unchecked Sendable {
    static let shared = PerfMetricKit()

    private enum Lifecycle {
        case idle
        case started
    }

    private static let logger = os.Logger(subsystem: "org.Petrichor.ios", category: "PerfMetricKit")
    private static let maxLogBytes: UInt64 = 2 * 1024 * 1024

    private let stateLock = OSAllocatedUnfairLock(initialState: Lifecycle.idle)
    private let ioQueue = DispatchQueue(label: "org.Petrichor.ios.metrickit", qos: .utility)

    override private init() {
        super.init()
    }

    func start() {
        let canStart = stateLock.withLock { state -> Bool in
            guard case .idle = state else { return false }
            state = .started
            return true
        }
        guard canStart else { return }
        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        Self.logger.debug("MetricKit subscriber registered")
        #endif
    }

    private func metricsDirectoryURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Metrics", isDirectory: true)
    }

    private func appendJSONLine<T: Encodable>(_ value: T, fileName: String) {
        let line: Data
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var encoded = try encoder.encode(value)
            encoded.append(0x0A)
            line = encoded
        } catch {
            Self.logger.error("Failed to encode MetricKit JSONL \(fileName): \(error.localizedDescription)")
            return
        }
        ioQueue.async { [weak self] in
            guard let dir = self?.metricsDirectoryURL() else { return }
            let fileManager = FileManager.default
            do {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
                let fileURL = dir.appendingPathComponent(fileName)
                Self.rotateIfOversized(at: fileURL, fileManager: fileManager)
                if fileManager.fileExists(atPath: fileURL.path) {
                    let handle = try FileHandle(forWritingTo: fileURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                } else {
                    try line.write(to: fileURL, options: .atomic)
                }
            } catch {
                Self.logger.error("Failed to persist MetricKit JSONL \(fileName): \(error.localizedDescription)")
            }
        }
    }

    private static func rotateIfOversized(at fileURL: URL, fileManager: FileManager) {
        guard let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? UInt64,
              size >= maxLogBytes else {
            return
        }
        let backupURL = fileURL.deletingPathExtension().appendingPathExtension("prev.jsonl")
        try? fileManager.removeItem(at: backupURL)
        try? fileManager.moveItem(at: fileURL, to: backupURL)
    }
}

#if canImport(MetricKit)
extension PerfMetricKit: MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let summary = Self.summarize(payload)
            let launchText = summary.launchFirstDrawMs.map { String(format: "%.1fms", $0) } ?? "n/a"
            let hangText = summary.hangTimeMs.map { String(format: "%.1fms", $0) } ?? "n/a"
            let hitchText = summary.scrollHitchRatioMsPerS.map { String(format: "%.2fms/s", $0) } ?? "n/a"
            let peakText = summary.peakMemoryMB.map { String(format: "%.1fMB", $0) } ?? "n/a"
            Self.logger.notice(
                """
                MetricKit payload launch=\(launchText, privacy: .public) hang=\(hangText, privacy: .public) \
                hitch=\(hitchText, privacy: .public) peakMem=\(peakText, privacy: .public)
                """
            )
            appendJSONLine(summary, fileName: "metrickit.jsonl")
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let summary = MetricKitDiagnosticSummary(
                timeStampBegin: payload.timeStampBegin,
                timeStampEnd: payload.timeStampEnd,
                hangCount: payload.hangDiagnostics?.count ?? 0,
                crashCount: payload.crashDiagnostics?.count ?? 0,
                cpuExceptionCount: payload.cpuExceptionDiagnostics?.count ?? 0,
                diskWriteExceptionCount: payload.diskWriteExceptionDiagnostics?.count ?? 0
            )
            Self.logger.notice(
                """
                MetricKit diagnostics hangs=\(summary.hangCount) crashes=\(summary.crashCount) \
                cpu=\(summary.cpuExceptionCount) disk=\(summary.diskWriteExceptionCount)
                """
            )
            appendJSONLine(summary, fileName: "metrickit-diagnostics.jsonl")
        }
    }

    nonisolated private static func summarize(_ payload: MXMetricPayload) -> MetricKitPayloadSummary {
        let launch = payload.applicationLaunchMetrics
        let responsiveness = payload.applicationResponsivenessMetrics
        let animation = payload.animationMetrics
        let memory = payload.memoryMetrics

        return MetricKitPayloadSummary(
            timeStampBegin: payload.timeStampBegin,
            timeStampEnd: payload.timeStampEnd,
            launchFirstDrawMs: launch.flatMap { histogramMedianMs($0.histogrammedTimeToFirstDraw) },
            launchOptimizedFirstDrawMs: launch.flatMap { histogramMedianMs($0.histogrammedOptimizedTimeToFirstDraw) },
            launchResumeMs: launch.flatMap { histogramMedianMs($0.histogrammedApplicationResumeTime) },
            hangTimeMs: responsiveness.flatMap { histogramMedianMs($0.histogrammedApplicationHangTime) },
            scrollHitchRatioMsPerS: animation?.scrollHitchTimeRatio.value,
            peakMemoryMB: memory?.peakMemoryUsage.converted(to: .megabytes).value,
            averageSuspendedMemoryMB: memory?.averageSuspendedMemory.averageMeasurement.converted(to: .megabytes).value
        )
    }

    nonisolated private static func histogramMedianMs(_ histogram: MXHistogram<UnitDuration>) -> Double? {
        var totalCount = 0
        var buckets: [(midpointMs: Double, count: Int)] = []
        let enumerator = histogram.bucketEnumerator
        while let bucket = enumerator.nextObject() as? MXHistogramBucket<UnitDuration> {
            let count = bucket.bucketCount
            guard count > 0 else { continue }
            let startMs = bucket.bucketStart.converted(to: .milliseconds).value
            let endMs = bucket.bucketEnd.converted(to: .milliseconds).value
            buckets.append(((startMs + endMs) * 0.5, count))
            totalCount += count
        }
        guard totalCount > 0 else { return nil }
        let target = (totalCount + 1) / 2
        var seen = 0
        for bucket in buckets {
            seen += bucket.count
            if seen >= target {
                return bucket.midpointMs
            }
        }
        return buckets.last?.midpointMs
    }
}
#endif
