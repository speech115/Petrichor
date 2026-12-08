import Foundation

actor ScanState {
    var processedCount = 0
    var failedFiles: [(url: URL, error: Error)] = []
    var skippedFiles: [(url: URL, extension: String)] = []

    func incrementProcessed(by count: Int) { processedCount += count }
    func addFailedFiles(_ files: [(url: URL, error: Error)]) { failedFiles.append(contentsOf: files) }
    func addSkippedFiles(_ files: [(url: URL, extension: String)]) { skippedFiles.append(contentsOf: files) }
    func getProcessedCount() -> Int { processedCount }
    func getFailedFiles() -> [(url: URL, error: Error)] { failedFiles }
    func getSkippedFiles() -> [(url: URL, extension: String)] { skippedFiles }
}

struct GlobalScanProgress {
    let processed: Int
    let total: Int
    let added: Int
    let isInitial: Bool
}

actor GlobalScanState {
    let totalFiles: Int
    let isInitialScan: Bool
    var processedFiles = 0
    var tracksAdded = 0

    init(totalFiles: Int, isInitialScan: Bool = false) {
        self.totalFiles = totalFiles
        self.isInitialScan = isInitialScan
    }

    func incrementProcessed(by count: Int) { processedFiles += count }
    func incrementTracksAdded(by count: Int) { tracksAdded += count }

    func getProgress() -> GlobalScanProgress {
        GlobalScanProgress(processed: processedFiles, total: totalFiles, added: tracksAdded, isInitial: isInitialScan)
    }
}
