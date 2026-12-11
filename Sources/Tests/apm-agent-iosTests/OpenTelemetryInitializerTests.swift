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
import ElasticApmTestSupport
import NIO
import OpenTelemetryApi
import OpenTelemetrySdk
import XCTest

@testable import ElasticApm

final class OpenTelemetryInitializerTests: XCTestCase {
  private var temporaryDirectory: URL!

  override func setUpWithError() throws {
    temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temporaryDirectory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: temporaryDirectory)
  }

  func testFlushHandsPendingLogsToExporterForBothTransports() throws {
    let previousRecording = CentralConfig().config
    CentralConfig().config = nil
    defer { CentralConfig().config = previousRecording }

    for connectionType in [AgentConnectionType.http, .grpc] {
      let exporter = WaitingLogRecordExporter(numberToWaitFor: 1)
      let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
      defer { XCTAssertNoThrow(try group.syncShutdownGracefully()) }
      let initializer = OpenTelemetryInitializer(
        group: group,
        sessionSampler: SessionSampler { 1.0 },
        exporters: .init(
          metric: WaitingMetricExporter(numberToWaitFor: 1),
          trace: WaitingSpanExporter(numberToWaitFor: 1),
          log: exporter))
      let configuration = AgentConfigBuilder()
        .withExportUrl(URL(string: "http://127.0.0.1:4318")!)
        .useConnectionType(connectionType)
        .build()
      let manager = AgentConfigManager(
        resource: Resource(), config: configuration,
        instrumentationConfig: InstrumentationConfiguration())
      if connectionType == .http {
        _ = initializer.initializeWithHttp(manager)
      } else {
        _ = initializer.initialize(manager)
      }
      defer {
        _ = initializer.logRecordProcessor?.shutdown()
        (OpenTelemetry.instance.tracerProvider as? TracerProviderSdk)?.shutdown()
        _ = (OpenTelemetry.instance.meterProvider as? MeterProviderSdk)?.shutdown()
      }

      let started = Date()
      OpenTelemetry.instance.loggerProvider
        .loggerBuilder(instrumentationScopeName: "LogFlushTests")
        .build().logRecordBuilder().setEventName("flush-test").emit()
      initializer.flushLogRecords()

      let record = try XCTUnwrap(exporter.waitForExport(timeout: 1)?.first)
      XCTAssertEqual(record.eventName, "flush-test")
      XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
  }

  func testCreatesSeparateDirectoryForEachSignal() throws {
    let paths = try OpenTelemetryInitializer.PersistenceSignal.allCases.map { signal in
      try XCTUnwrap(
        OpenTelemetryInitializer.createPersistenceFolder(
          for: signal, baseDirectory: temporaryDirectory))
    }

    XCTAssertEqual(Set(paths).count, 3)
    XCTAssertEqual(
      Set(paths.map(\.lastPathComponent)),
      Set(["logs", "traces", "metrics"]))

    for path in paths {
      var isDirectory: ObjCBool = false
      XCTAssertTrue(
        FileManager.default.fileExists(
          atPath: path.path, isDirectory: &isDirectory))
      XCTAssertTrue(isDirectory.boolValue)
    }
  }

  func testFlushPreservesPendingRecordsBehindInFlightExport() {
    let previousRecording = CentralConfig().config
    CentralConfig().config = nil
    defer { CentralConfig().config = previousRecording }

    let exportStarted = expectation(description: "Earlier export entered")
    let flushAttempted = expectation(description: "Pending record flush attempted")
    let exporter = BlockingLogExporter(exportStarted: exportStarted)
    let flushes = DispatchGroup()
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let initializer = OpenTelemetryInitializer(
      group: group,
      sessionSampler: SessionSampler { 1.0 },
      exporters: .init(
        metric: WaitingMetricExporter(numberToWaitFor: 1),
        trace: WaitingSpanExporter(numberToWaitFor: 1),
        log: exporter))
    let configuration = AgentConfigBuilder()
      .withExportUrl(URL(string: "http://127.0.0.1:4318")!)
      .build()
    let manager = AgentConfigManager(
      resource: Resource(), config: configuration,
      instrumentationConfig: InstrumentationConfiguration())
    _ = initializer.initializeWithHttp(manager)
    defer {
      exporter.release()
      XCTAssertEqual(flushes.wait(timeout: .now() + 10), .success)
      _ = initializer.logRecordProcessor?.shutdown()
      (OpenTelemetry.instance.tracerProvider as? TracerProviderSdk)?.shutdown()
      _ = (OpenTelemetry.instance.meterProvider as? MeterProviderSdk)?.shutdown()
      XCTAssertNoThrow(try group.syncShutdownGracefully())
    }

    let logger = OpenTelemetry.instance.loggerProvider
      .loggerBuilder(instrumentationScopeName: "LogFlushTests").build()
    logger.logRecordBuilder().setEventName("earlier-export").emit()
    flushes.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      initializer.flushLogRecords()
      flushes.leave()
    }
    guard XCTWaiter.wait(for: [exportStarted], timeout: 5) == .completed else {
      XCTFail("The earlier export did not enter")
      return
    }

    logger.logRecordBuilder().setEventName("pending-export").emit()
    flushes.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      flushAttempted.fulfill()
      initializer.flushLogRecords()
      flushes.leave()
    }
    guard XCTWaiter.wait(for: [flushAttempted], timeout: 5) == .completed else {
      XCTFail("The pending record flush was not attempted")
      return
    }

    // Keep the serial exporter occupied past the short cancellation boundary.
    Thread.sleep(forTimeInterval: 2.5)
    exporter.release()
    XCTAssertEqual(flushes.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(exporter.records.map(\.eventName), ["earlier-export", "pending-export"])
  }

  func testRemovesLegacyFilesAndPreservesNestedDirectories() throws {
    let legacyFile = temporaryDirectory.appendingPathComponent("807190670176")
    let nestedDirectory = temporaryDirectory.appendingPathComponent(
      "existing-signal", isDirectory: true)
    let nestedFile = nestedDirectory.appendingPathComponent("batch")
    try Data("legacy".utf8).write(to: legacyFile)
    try FileManager.default.createDirectory(
      at: nestedDirectory, withIntermediateDirectories: true)
    try Data("nested".utf8).write(to: nestedFile)

    XCTAssertNotNil(
      OpenTelemetryInitializer.createPersistenceFolder(
        for: .logs, baseDirectory: temporaryDirectory))

    XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: nestedFile.path))
  }

  func testCleanupFailureDoesNotDisableIsolatedStorage() throws {
    let logsDirectory = temporaryDirectory.appendingPathComponent(
      "logs", isDirectory: true)
    let legacyFile = temporaryDirectory.appendingPathComponent("807190670176")
    try FileManager.default.createDirectory(
      at: logsDirectory, withIntermediateDirectories: true)
    try Data("legacy".utf8).write(to: legacyFile)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: temporaryDirectory.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: temporaryDirectory.path)
    }

    let result = OpenTelemetryInitializer.createPersistenceFolder(
      for: .logs, baseDirectory: temporaryDirectory)

    XCTAssertEqual(result, logsDirectory)
    XCTAssertTrue(FileManager.default.fileExists(atPath: legacyFile.path))
  }
}

private final class BlockingLogExporter: LogRecordExporter, @unchecked Sendable {
  private let condition = NSCondition()
  private let exportStarted: XCTestExpectation
  private var hasStarted = false
  private var isReleased = false
  private var exportedRecords = [ReadableLogRecord]()

  init(exportStarted: XCTestExpectation) {
    self.exportStarted = exportStarted
  }

  var records: [ReadableLogRecord] {
    condition.lock()
    defer { condition.unlock() }
    return exportedRecords
  }

  func export(logRecords: [ReadableLogRecord], explicitTimeout: TimeInterval? = nil) -> ExportResult {
    condition.lock()
    defer { condition.unlock() }
    if !hasStarted {
      hasStarted = true
      exportStarted.fulfill()
      let deadline = Date().addingTimeInterval(10)
      while !isReleased {
        guard condition.wait(until: deadline) else { return .failure }
      }
    }
    exportedRecords.append(contentsOf: logRecords)
    return .success
  }

  func release() {
    condition.lock()
    isReleased = true
    condition.broadcast()
    condition.unlock()
  }

  func forceFlush(explicitTimeout: TimeInterval? = nil) -> ExportResult { .success }

  func shutdown(explicitTimeout: TimeInterval? = nil) { release() }
}
