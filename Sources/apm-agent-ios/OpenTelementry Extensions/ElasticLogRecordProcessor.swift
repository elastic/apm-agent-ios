// Copyright © 2023 Elasticsearch BV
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
import OpenTelemetryApi
import OpenTelemetrySdk

public struct ElasticLogRecordProcessor: LogRecordProcessor {
  var processor: FilteringLogRecordProcessor
  var attributeInterceptor: AnyInterceptor<[String: AttributeValue]>
  internal init(
    logRecordExporter: LogRecordExporter,
    configuration: AgentConfiguration,
    scheduleDelay: TimeInterval = 5,
    exportTimeout: TimeInterval = 30,
    maxQueueSize: Int = 2048,
    maxExportBatchSize: Int = 512,
    willExportCallback: ((inout [ReadableLogRecord]) -> Void)? = nil
  ) {
    self.attributeInterceptor = configuration.logRecordAttributeInterceptor
      .join { attributes in
          var newAttributes = attributes
          newAttributes[SemanticConventions.Session.id.rawValue] = .string(
            SessionManager.instance.session())
          return newAttributes
        }
      .join { attributes in
          var newAttributes = attributes
          #if os(iOS) && !targetEnvironment(macCatalyst)
        newAttributes[SemanticConventions.Network.connectionType.rawValue] = AttributeValue
            .string(NetworkStatusManager().status())
          #endif // os(iOS) && !targetEnvironment(macCatalyst)
          return newAttributes
        }

    processor = FilteringLogRecordProcessor(
      processor: BatchLogRecordProcessor(
        logRecordExporter: logRecordExporter, scheduleDelay: scheduleDelay,
        exportTimeout: exportTimeout, maxQueueSize: maxQueueSize,
        maxExportBatchSize: maxExportBatchSize, willExportCallback: willExportCallback),
      filters: configuration.logFilters)
  }

  public func onEmit(logRecord: OpenTelemetrySdk.ReadableLogRecord) {
    guard CentralConfig().data.recording else {
      return
    }
    var appendedLogRecord = MutableLogRecord(from: logRecord)
    if appendedLogRecord.attributes["app.screen.name"] == nil,
       let screen = DefaultScreenRecorder.shared.currentScreen {
      appendedLogRecord.attributes["app.screen.name"] = .string(screen)
    }
    appendedLogRecord.attributes = attributeInterceptor.intercept(appendedLogRecord.attributes)
    let finalLogRecord = appendedLogRecord.finish()

    processor.onEmit(logRecord: finalLogRecord)

  }

  public func forceFlush(explicitTimeout: TimeInterval? = nil) -> OpenTelemetrySdk.ExportResult {
    processor.forceFlush(explicitTimeout: explicitTimeout)
  }

  public func shutdown(explicitTimeout: TimeInterval? = nil) -> OpenTelemetrySdk.ExportResult {
    processor.shutdown(explicitTimeout: explicitTimeout)
  }

}
