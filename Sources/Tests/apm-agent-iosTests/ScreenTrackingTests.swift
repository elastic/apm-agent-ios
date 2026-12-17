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

import ElasticApmTestSupport
import Foundation
import NIO
import OpenTelemetryApi
import OpenTelemetrySdk
import XCTest

@testable import ElasticApm

final class ScreenTrackingTests: XCTestCase {
  func testInterceptorsReplaceScreenOnSpansLogsAndLoads() throws {
    try assertScreenInterception(removing: false)
  }

  func testInterceptorsRemoveScreenFromSpansLogsAndLoads() throws {
    try assertScreenInterception(removing: true)
  }

  private func assertScreenInterception(removing: Bool) throws {
    let interceptor = ClosureInterceptor<[String: AttributeValue]> { attributes in
      var result = attributes
      if let screen = attributes["app.screen.name"] {
        result["app.screen.name"] = removing ? nil : .string("sanitized-\(screen.description)")
      }
      return result
    }
    let configuration = AgentConfigBuilder()
      .withExportUrl(URL(string: "https://unused.invalid")!)
      .addSpanAttributeInterceptor(interceptor)
      .addLogRecordAttributeInterceptor(interceptor)
      .build()
    let harness = ScreenLoadTelemetryHarness(configuration: configuration)
    defer { harness.shutdown() }
    let recorder = DefaultScreenRecorder.shared
    recorder.setCurrentScreen("Cart")
    harness.tracer.spanBuilder(spanName: "global").startSpan().end()
    harness.tracer.spanBuilder(spanName: "explicit")
      .setAttribute(key: "app.screen.name", value: "Own").startSpan().end()
    let logger = OpenTelemetry.instance.loggerProvider.loggerBuilder(instrumentationScopeName: "screen-test").build()
    logger.logRecordBuilder().setEventName("global").emit()
    logger.logRecordBuilder().setEventName("explicit")
      .setAttributes(["app.screen.name": .string("Own")]).emit()
    let load = recorder.startScreenLoad("Checkout")
    load.end()
    let expected = ["global": "Cart", "explicit": "Own", "elastic.app.screen.load": "Checkout"]
    let spans = try harness.spans()
    let logs = try harness.logs()
    XCTAssertEqual(spans.count, 3)
    XCTAssertEqual(logs.count, 2)
    for span in spans {
      let name = try XCTUnwrap(expected[span.name])
      XCTAssertEqual(span.attributes["app.screen.name"], removing ? nil : .string("sanitized-\(name)"))
    }
    for log in logs {
      let name = try XCTUnwrap(expected[log.eventName ?? ""])
      XCTAssertEqual(log.attributes["app.screen.name"], removing ? nil : .string("sanitized-\(name)"))
    }
  }

  func testExplicitRecordScreenSurvivesDefaultStamping() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { harness.shutdown() }
    DefaultScreenRecorder.shared.setCurrentScreen("Cart")
    harness.tracer.spanBuilder(spanName: "explicit")
      .setAttribute(key: "app.screen.name", value: "Own").startSpan().end()
    let logger = OpenTelemetry.instance.loggerProvider.loggerBuilder(instrumentationScopeName: "screen-test").build()
    logger.logRecordBuilder().setEventName("explicit")
      .setAttributes(["app.screen.name": .string("Own")]).emit()
    XCTAssertEqual(try harness.spans().first?.attributes["app.screen.name"], .string("Own"))
    XCTAssertEqual(try harness.logs().first?.attributes["app.screen.name"], .string("Own"))
  }

  func testConcurrentReadersWritersAndLoadEndingsPreserveExportedTelemetry() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { harness.shutdown() }
    let recorder = DefaultScreenRecorder.shared
    let logger = OpenTelemetry.instance.loggerProvider.loggerBuilder(instrumentationScopeName: "screen-test").build()
    let iterations = 40
    DispatchQueue.concurrentPerform(iterations: iterations) { index in
      let name = "Screen-\(index)"
      let load = recorder.startScreenLoad(name)
      recorder.setCurrentScreen(name)
      harness.tracer.spanBuilder(spanName: "work-\(index)").startSpan().end()
      logger.logRecordBuilder().setEventName("work-\(index)").emit()
      load.end()
      load.end()
    }
    harness.tracer.spanBuilder(spanName: "after").startSpan().end()
    let spans = try harness.spans()
    let logs = try harness.logs()
    let loads = spans.filter { $0.name == "elastic.app.screen.load" }
    let allowedNames = Set((0..<iterations).map { "Screen-\($0)" })
    XCTAssertEqual(loads.count, iterations)
    XCTAssertEqual(Set(loads.compactMap { $0.attributes["app.screen.name"]?.description }), allowedNames)
    XCTAssertEqual(spans.count, iterations * 2 + 1)
    XCTAssertEqual(logs.count, iterations)
    for span in spans {
      XCTAssertTrue(allowedNames.contains(try XCTUnwrap(span.attributes["app.screen.name"]?.description)))
      if let parent = span.parentSpanId {
        let load = try XCTUnwrap(loads.first { $0.spanId == parent })
        XCTAssertEqual(span.traceId, load.traceId)
      }
    }
    for log in logs {
      XCTAssertTrue(allowedNames.contains(try XCTUnwrap(log.attributes["app.screen.name"]?.description)))
    }
    XCTAssertNil(spans.first { $0.name == "after" }?.parentSpanId)
  }

  func testLoadsEndOnceAndOnlyTheirOwnHandleEndsThem() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { harness.shutdown() }
    let recorder: ScreenRecorder = DefaultScreenRecorder.shared
    recorder.setCurrentScreen("NoLoad")
    harness.tracer.spanBuilder(spanName: "set-only").startSpan().end()
    XCTAssertEqual(try harness.spans().map(\.name), ["set-only"])

    let first = recorder.startScreenLoad("Cart")
    let second = recorder.startScreenLoad("Checkout")
    first.end()
    first.end()
    let superseded = try harness.spans()
    XCTAssertEqual(superseded.count, 1)
    XCTAssertEqual(superseded.first?.name, "elastic.app.screen.load")
    XCTAssertEqual(superseded.first?.attributes["app.screen.name"], .string("Cart"))
    let child = harness.tracer.spanBuilder(spanName: "during-second").startSpan()
    let childClock = (child as? SpanSdk)?.clock
    let loadClock = (DefaultScreenRecorder.shared.loadSpan as? SpanSdk)?.clock
    XCTAssertTrue(childClock != nil && childClock === loadClock)
    child.end()
    second.end()
    second.end()
    let finished = try harness.spans()
    XCTAssertEqual(finished.count, 2)
    let load = try XCTUnwrap(finished.first { $0.name == "elastic.app.screen.load" })
    XCTAssertEqual(load.attributes["app.screen.name"], .string("Checkout"))
    XCTAssertEqual(finished.first { $0.name == "during-second" }?.parentSpanId, load.spanId)
    XCTAssertNil(load.parentSpanId)
  }

  func testFallbackParentAcrossThreadsAndExplicitParentPrecedence() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { harness.shutdown() }
    let recorder = DefaultScreenRecorder.shared
    let load = recorder.startScreenLoad("Cart")
    let background = expectation(description: "background child")
    DispatchQueue.global().async {
      harness.tracer.spanBuilder(spanName: "background-child").startSpan().end()
      background.fulfill()
    }
    wait(for: [background], timeout: 5)
    let parent = harness.tracer.spanBuilder(spanName: "explicit-parent").setNoParent().startSpan()
    harness.tracer.spanBuilder(spanName: "explicit-child").setParent(parent).startSpan().end()
    harness.tracer.spanBuilder(spanName: "context-child").setParent(parent.context).startSpan().end()
    harness.tracer.spanBuilder(spanName: "root").setNoParent().startSpan().end()
    OpenTelemetry.instance.contextProvider.withActiveSpan(parent) {
      harness.tracer.spanBuilder(spanName: "active-child").startSpan().end()
    }
    parent.end()
    let reused = harness.tracer.spanBuilder(spanName: "reused")
    reused.startSpan().end()
    load.end()
    reused.startSpan().end()
    harness.tracer.spanBuilder(spanName: "after").startSpan().end()

    let spans = try harness.spans()
    let exportedLoad = try XCTUnwrap(spans.first { $0.name == "elastic.app.screen.load" })
    XCTAssertEqual(spans.count, 10)
    XCTAssertEqual(exportedLoad.attributes["app.screen.name"], .string("Cart"))
    XCTAssertEqual(spans.first { $0.name == "background-child" }?.parentSpanId, exportedLoad.spanId)
    for name in ["explicit-child", "context-child", "active-child"] {
      XCTAssertEqual(spans.first { $0.name == name }?.parentSpanId, parent.context.spanId)
    }
    for name in ["root", "after", "explicit-parent"] {
      XCTAssertNil(spans.first { $0.name == name }?.parentSpanId)
    }
    let reusedSpans = spans.filter { $0.name == "reused" }
    XCTAssertEqual(reusedSpans.first?.parentSpanId, exportedLoad.spanId)
    XCTAssertNil(reusedSpans.last?.parentSpanId)
  }

  func testConcurrentLoadEndingsDoNotDuplicateSpans() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { harness.shutdown() }
    let load = DefaultScreenRecorder.shared.startScreenLoad("Concurrent")
    DispatchQueue.concurrentPerform(iterations: 50) { _ in load.end() }
    XCTAssertEqual(try harness.spans().filter { $0.name == "elastic.app.screen.load" }.count, 1)
  }

  func testCurrentScreenOnExportedSpansAndLogs() throws {
    DefaultScreenRecorder.shared.beginRun()
    defer { DefaultScreenRecorder.shared.beginRun() }
    let configuration = AgentConfigBuilder().build()
    let spanExporter = WaitingSpanExporter(numberToWaitFor: 4)
    let logExporter = WaitingLogRecordExporter(numberToWaitFor: 4)
    let provider = TracerProviderBuilder()
      .add(spanProcessor: ElasticSpanProcessor(
        spanExporter: spanExporter, agentConfiguration: configuration))
      .build()
    let logProcessor = ElasticLogRecordProcessor(
      logRecordExporter: logExporter, configuration: configuration)
    let loggerProvider = LoggerProviderBuilder().with(processors: [logProcessor]).build()
    defer { provider.shutdown() }
    let tracer = provider.get(instrumentationName: "screen-test")
    let logger = loggerProvider.loggerBuilder(instrumentationScopeName: "screen-test").build()
    func emit(_ name: String) {
      tracer.spanBuilder(spanName: name).startSpan().end()
      logger.logRecordBuilder().setEventName(name).emit()
    }
    emit("before")
    let recorder: ScreenRecorder = DefaultScreenRecorder.shared
    recorder.setCurrentScreen("Cart")
    let earlier = tracer.spanBuilder(spanName: "earlier").startSpan()
    logger.logRecordBuilder().setEventName("earlier").emit()
    recorder.setCurrentScreen("Checkout")
    emit("after")
    earlier.end()
    let written = expectation(description: "background screen write")
    DispatchQueue.global().async {
      recorder.setCurrentScreen("Receipt")
      written.fulfill()
    }
    wait(for: [written], timeout: 5)
    emit("background")
    provider.forceFlush()
    XCTAssertEqual(logProcessor.forceFlush(), .success)
    let spans = try XCTUnwrap(spanExporter.waitForExport())
    let logs = try XCTUnwrap(logExporter.waitForExport())
    let expected: [String: String] = [
      "earlier": "Cart", "after": "Checkout", "background": "Receipt"
    ]
    XCTAssertEqual(spans.count, 4)
    XCTAssertEqual(logs.count, 4)
    for span in spans {
      XCTAssertEqual(span.attributes["app.screen.name"], expected[span.name].map(AttributeValue.string))
    }
    for log in logs {
      XCTAssertEqual(log.attributes["app.screen.name"], expected[log.eventName ?? ""].map(AttributeValue.string))
    }
  }
}

final class ScreenLoadTelemetryHarness {
  let exporter = WaitingSpanExporter(numberToWaitFor: 1)
  let logExporter = WaitingLogRecordExporter(numberToWaitFor: 1)
  let initializer: OpenTelemetryInitializer
  let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
  let previousTracer = OpenTelemetry.instance.tracerProvider
  let previousLogger = OpenTelemetry.instance.loggerProvider
  let previousMeter = OpenTelemetry.instance.meterProvider
  var tracer: Tracer { OpenTelemetry.instance.tracerProvider.get(instrumentationName: "screen-test") }

  init(configuration: AgentConfiguration? = nil) {
    DefaultScreenRecorder.shared.beginRun()
    let configuration = configuration ?? AgentConfigBuilder()
      .withExportUrl(URL(string: "https://unused.invalid")!).build()
    let manager = AgentConfigManager(
      resource: Resource(), config: configuration,
      instrumentationConfig: InstrumentationConfigBuilder().build())
    initializer = OpenTelemetryInitializer(
      group: group, sessionSampler: SessionSampler { 1.0 },
      exporters: .init(
        metric: WaitingMetricExporter(numberToWaitFor: 1), trace: exporter, log: logExporter))
    _ = initializer.initializeWithHttp(manager)
  }

  func spans() throws -> [SpanData] {
    testTracerProvider?.forceFlush()
    return try XCTUnwrap(exporter.waitForExport())
  }

  func logs() throws -> [ReadableLogRecord] {
    initializer.flushLogRecords()
    return try XCTUnwrap(logExporter.waitForExport())
  }

  func shutdown() {
    DefaultScreenRecorder.shared.beginRun()
    testTracerProvider?.shutdown()
    _ = (OpenTelemetry.instance.meterProvider as? MeterProviderSdk)?.shutdown()
    OpenTelemetry.registerTracerProvider(tracerProvider: previousTracer)
    OpenTelemetry.registerLoggerProvider(loggerProvider: previousLogger)
    OpenTelemetry.registerMeterProvider(meterProvider: previousMeter)
    try? group.syncShutdownGracefully()
  }
}
