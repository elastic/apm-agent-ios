// Copyright © 2026 Elasticsearch BV
//
//   Licensed under the Apache License, Version 2.0 (the "License");
//   you may not use this file except in compliance with the License.
//   You may obtain a copy of the License at
//
//       http://www.apache.org/licenses/LICENSE-2.0
//
//   Unless required by applicable law or agreed to in writing, software
//   distributed under the License is distributed on an "AS IS" BASIS,
//   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//   See the License for the specific language governing permissions and
//   limitations under the License.

import Foundation
import OpenTelemetrySdk

// Drops log records rejected by any configured log filter and forwards the rest to the wrapped processor.
// Used by both the main log pipeline and crash reporting.
struct FilteringLogRecordProcessor: LogRecordProcessor {
  let processor: LogRecordProcessor
  let filters: [SignalFilter<ReadableLogRecord>]

  func onEmit(logRecord: ReadableLogRecord) {
    guard filters.allSatisfy({ $0.shouldInclude(logRecord) }) else { return }
    processor.onEmit(logRecord: logRecord)
  }

  func forceFlush(explicitTimeout: TimeInterval? = nil) -> ExportResult {
    processor.forceFlush(explicitTimeout: explicitTimeout)
  }

  func shutdown(explicitTimeout: TimeInterval? = nil) -> ExportResult {
    processor.shutdown(explicitTimeout: explicitTimeout)
  }
}
