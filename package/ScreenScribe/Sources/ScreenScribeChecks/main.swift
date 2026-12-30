import Foundation
import ScreenScribeCore

let exporterStatus = ExporterChecks.run()
let batchStatus = BatchChecks.run()
let transcriptionStatus = TranscriptionChecks.run()
exit(exporterStatus == 0 && batchStatus == 0 && transcriptionStatus == 0 ? 0 : 1)
