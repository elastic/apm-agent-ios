// Copyright © 2021 Elasticsearch BV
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

import OpenTelemetryApi
import OpenTelemetrySdk
import ElasticApmTestSupport
@testable import ElasticApm
import XCTest

final class SessionManagerTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suite: String!
  private var original: SessionManager!
  private var date = Date()
  private var clock: SessionTestClock!

  override func setUp() {
    suite = "SessionManagerTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)!
    original = SessionManager.instance
    date = Date()
    clock = SessionTestClock(now: date.addingTimeInterval(120))
    SessionManager.instance = SessionManager(userDefaults: defaults, now: { self.date }, clock: clock)
  }

  override func tearDown() {
    SessionManager.instance.flushSessionStarts()
    SessionManager.instance.storageQueue.sync {}
    SessionManager.instance = original
    defaults.removePersistentDomain(forName: suite)
  }

  func testFirstSessionAndIdleRotation() {
    let first = SessionManager.instance.snapshot()
    XCTAssertNil(first.previousId)
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    XCTAssertFalse(SessionManager.instance.isValid())
    XCTAssertEqual(SessionManager.instance.session(false), first.id)
    let next = SessionManager.instance.snapshot()
    XCTAssertNotEqual(next.id, first.id)
    XCTAssertEqual(next.previousId, first.id)
    XCTAssertTrue(SessionManager.instance.isValid())
  }

  func testActivityExtendsSession() {
    let first = SessionManager.instance.session()
    date.addTimeInterval(SessionManager.sessionTimeout - 1)
    SessionManager.instance.updateTimeout()
    date.addTimeInterval(SessionManager.sessionTimeout - 1)
    XCTAssertEqual(SessionManager.instance.session(), first)
  }

  func testPairSurvivesRelaunchAndHasNoPreviousAgeCutoff() {
    let first = SessionManager.instance.session()
    date.addTimeInterval(48 * 60 * 60)
    let next = SessionManager.instance.snapshot()
    SessionManager.instance.storageQueue.sync {}
    XCTAssertEqual(defaults.string(forKey: SessionManager.sessionIdKey), next.id)
    XCTAssertEqual(defaults.string(forKey: SessionManager.sessionPreviousIdKey), first)
    XCTAssertEqual(defaults.double(forKey: SessionManager.sessionTimerKey), date.timeIntervalSince1970)
    XCTAssertNil(defaults.object(forKey: "elastic.session.state"))
    let restored = SessionManager(userDefaults: defaults, now: { self.date })
    XCTAssertEqual(restored.snapshot(false).id, next.id)
    XCTAssertEqual(restored.snapshot(false).previousId, first)
  }

  func testSavedSessionIsRestoredAndBecomesPredecessor() {
    let legacyDefaults = UserDefaults(suiteName: suite + ".legacy")!
    defer { legacyDefaults.removePersistentDomain(forName: suite + ".legacy") }
    let id = UUID().uuidString
    legacyDefaults.set(id, forKey: SessionManager.sessionIdKey)
    legacyDefaults.set(date.timeIntervalSince1970, forKey: SessionManager.sessionTimerKey)
    let restored = SessionManager(userDefaults: legacyDefaults, now: { self.date })
    XCTAssertEqual(restored.session(false), id)
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    XCTAssertEqual(restored.snapshot().previousId, id)
    restored.storageQueue.sync {}
  }

  func testExportedSpansAndLogsCarryTheSameSessionPair() throws {
    let spans = WaitingSpanExporter(numberToWaitFor: 2)
    let logs = WaitingLogRecordExporter(numberToWaitFor: 2)
    let provider = TracerProviderBuilder().add(spanProcessor: ElasticSpanProcessor(
      spanExporter: spans, agentConfiguration: AgentConfiguration())).build()
    let logProcessor = ElasticLogRecordProcessor(
      logRecordExporter: logs, configuration: AgentConfiguration())
    let loggerProvider = LoggerProviderBuilder().with(processors: [logProcessor]).build()
    defer {
      provider.shutdown()
      _ = logProcessor.shutdown()
    }
    let tracer = provider.get(instrumentationName: "session-tests")
    let logger = loggerProvider.loggerBuilder(instrumentationScopeName: "session-tests").build()
    let first = SessionManager.instance.session()
    tracer.spanBuilder(spanName: "first").startSpan().end()
    logger.logRecordBuilder().setEventName("first").emit()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    tracer.spanBuilder(spanName: "next").startSpan().end()
    logger.logRecordBuilder().setEventName("next").emit()
    provider.forceFlush()
    _ = logProcessor.forceFlush()
    let exportedSpans = try XCTUnwrap(spans.waitForExport())
    let exportedLogs = try XCTUnwrap(logs.waitForExport())
    XCTAssertNil(exportedSpans.first { $0.name == "first" }?.attributes["session.previous_id"])
    XCTAssertNil(exportedLogs.first { $0.eventName == "first" }?.attributes["session.previous_id"])
    for attributes in [
      try XCTUnwrap(exportedSpans.first { $0.name == "next" }).attributes,
      try XCTUnwrap(exportedLogs.first { $0.eventName == "next" }).attributes
    ] {
      XCTAssertEqual(attributes["session.previous_id"], .string(first))
      XCTAssertEqual(attributes["session.id"], .string(SessionManager.instance.session(false)))
      XCTAssertNotEqual(attributes["session.id"], attributes["session.previous_id"])
    }
  }

  func testConcurrentActivityRotatesOnceAndKeepsPairTogether() {
    let first = SessionManager.instance.session()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    DispatchQueue.concurrentPerform(iterations: 100) { _ in
      let snapshot = SessionManager.instance.snapshot()
      XCTAssertEqual(snapshot.previousId, first)
      XCTAssertNotEqual(snapshot.id, first)
    }
    let next = SessionManager.instance.snapshot(false)
    SessionManager.instance.storageQueue.sync {}
    let restored = SessionManager(userDefaults: defaults, now: { self.date })
    XCTAssertEqual(restored.session(false), next.id)
    XCTAssertEqual(restored.snapshot(false).previousId, first)
  }

  func testSessionStartsWaitForLoggerAndKeepTheirOriginalPair() throws {
    let manager = SessionManager.instance
    let first = manager.snapshot(false)
    let firstTimestamp = clock.now
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    clock.now.addTimeInterval(10)
    let secondTimestamp = clock.now
    let second = manager.snapshot()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    clock.now.addTimeInterval(10)
    let thirdTimestamp = clock.now
    let third = manager.snapshot()
    clock.now.addTimeInterval(60)
    let logs = WaitingLogRecordExporter(numberToWaitFor: 3)
    let processor = ElasticLogRecordProcessor(
      logRecordExporter: logs, configuration: AgentConfiguration())
    let provider = LoggerProviderBuilder().with(clock: clock).with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    let logger = provider.loggerBuilder(instrumentationScopeName: "session-tests").build()
    manager.startEvents(logger: logger)
    manager.startEvents(logger: logger)
    _ = manager.session()
    manager.flushSessionStarts()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 3)
    let starts = zip([first, second, third], [firstTimestamp, secondTimestamp, thirdTimestamp])
    for (event, (session, timestamp)) in zip(events, starts) {
      XCTAssertEqual(event.timestamp, timestamp)
      XCTAssertEqual(event.observedTimestamp, clock.now)
      XCTAssertEqual(event.eventName, "session.start")
      XCTAssertEqual(event.attributes["session.id"], .string(session.id))
      XCTAssertEqual(event.attributes["session.previous_id"], session.previousId.map(AttributeValue.string))
    }
    XCTAssertNil(logs.waitForExport(timeout: 0.05))
  }

  func testResumedSessionEmitsNothingAndNextRotationEmitsOnce() throws {
    let manager = SessionManager.instance
    let first = manager.snapshot(false)
    manager.storageQueue.sync {}
    let restored = SessionManager(userDefaults: defaults, now: { self.date })
    SessionManager.instance = restored
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    let processor = ElasticLogRecordProcessor(
      logRecordExporter: logs, configuration: AgentConfiguration())
    let provider = LoggerProviderBuilder().with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    restored.startEvents(logger: provider.loggerBuilder(instrumentationScopeName: "session-tests").build())
    _ = restored.session()
    restored.flushSessionStarts()
    _ = processor.forceFlush()
    XCTAssertNil(logs.waitForExport(timeout: 0.05))
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    let next = restored.snapshot()
    restored.flushSessionStarts()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].eventName, "session.start")
    XCTAssertEqual(events[0].attributes["session.id"], .string(next.id))
    XCTAssertEqual(events[0].attributes["session.previous_id"], .string(first.id))
  }

  func testConcurrentActivityEmitsOneStartAfterNotifyingObservers() throws {
    let manager = SessionManager.instance
    manager.storageQueue.sync {}
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    let didNotify = DispatchSemaphore(value: 0)
    let observation = NotificationCenter.default.addObserver(
      forName: .elasticSessionManagerDidRefreshSession, object: nil, queue: nil
    ) { notification in
      guard notification.object as? SessionManager === manager else { return }
      XCTAssertEqual(manager.session(false), (notification.userInfo?["id"] as? UUID)?.uuidString)
      didNotify.signal()
    }
    defer { NotificationCenter.default.removeObserver(observation) }
    var configuration = AgentConfiguration()
    configuration.logFilters = [SignalFilter<ReadableLogRecord> { record in
      if record.attributes["session.previous_id"] != nil {
        XCTAssertEqual(didNotify.wait(timeout: .now()), .success)
      }
      return true
    }]
    let processor = ElasticLogRecordProcessor(logRecordExporter: logs, configuration: configuration)
    let provider = LoggerProviderBuilder().with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    manager.startEvents(logger: provider.loggerBuilder(instrumentationScopeName: "session-tests").build())
    manager.flushSessionStarts()
    _ = processor.forceFlush()
    _ = logs.waitForExport()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    DispatchQueue.concurrentPerform(iterations: 100) { _ in _ = manager.session() }
    manager.flushSessionStarts()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].eventName, "session.start")
  }

  func testSessionStartsUseTheNormalLogFilter() throws {
    let manager = SessionManager.instance
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    var configuration = AgentConfiguration()
    configuration.logFilters = [SignalFilter<ReadableLogRecord> { $0.eventName != "session.start" }]
    let processor = ElasticLogRecordProcessor(logRecordExporter: logs, configuration: configuration)
    let provider = LoggerProviderBuilder().with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    let logger = provider.loggerBuilder(instrumentationScopeName: "session-tests").build()
    manager.startEvents(logger: logger)
    manager.flushSessionStarts()
    logger.logRecordBuilder().setEventName("app-event").emit()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].eventName, "app-event")
  }

  func testPublicFlushIncludesQueuedSessionStarts() throws {
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    try withPublicAgent(logs: logs) { manager in
      manager.storageQueue.sync {}
      ElasticApmAgent.flushLogRecords()
      _ = try XCTUnwrap(logs.waitForExport())

      let queueBlocked = expectation(description: "session event delivery held")
      let releaseQueue = DispatchSemaphore(value: 0)
      manager.eventQueue.async {
        queueBlocked.fulfill()
        releaseQueue.wait()
      }
      wait(for: [queueBlocked], timeout: 10)
      date.addTimeInterval(SessionManager.sessionTimeout + 1)
      OpenTelemetry.instance.loggerProvider.loggerBuilder(instrumentationScopeName: "public-flush-test")
        .build().logRecordBuilder().setEventName("activity").emit()
      let session = manager.snapshot(false)
      let flushed = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        ElasticApmAgent.flushLogRecords()
        flushed.signal()
      }
      let earlyResult = flushed.wait(timeout: .now() + 0.1)
      releaseQueue.signal()
      if earlyResult == .timedOut {
        XCTAssertEqual(flushed.wait(timeout: .now() + 10), .success)
      }
      XCTAssertEqual(earlyResult, .timedOut, "Flush returned before the session start reached the processor")
      let events = try XCTUnwrap(logs.waitForExport())
      XCTAssertEqual(events.count, 2)
      XCTAssertEqual(Set(events.compactMap(\.eventName)), ["activity", "session.start"])
      XCTAssertTrue(events.allSatisfy { $0.attributes["session.id"] == .string(session.id) })
    }
  }

  func testMainThreadFlushDoesNotWaitForDefaultsObservers() throws {
    XCTAssertTrue(Thread.isMainThread)
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    try withPublicAgent(logs: logs) { manager in
      manager.storageQueue.sync {}
      ElasticApmAgent.flushLogRecords()
      _ = try XCTUnwrap(logs.waitForExport())
      let observed = DispatchSemaphore(value: 0)
      let observer = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
      ) { _ in
        XCTAssertTrue(Thread.isMainThread)
        observed.signal()
      }
      defer { NotificationCenter.default.removeObserver(observer) }

      // Main cannot deliver the observer until flush returns. Waiting for persistence
      // here would leave its writer waiting for main, and main waiting for the writer.
      date.addTimeInterval(SessionManager.sessionTimeout + 1)
      let session = manager.snapshot()
      let returned = DispatchSemaphore(value: 0)
      let checked = expectation(description: "main-thread flush returns within its deadline")
      DispatchQueue.global().async {
        XCTAssertEqual(returned.wait(timeout: .now() + 10), .success,
                       "Main-thread flush waited for defaults observers")
        checked.fulfill()
      }
      ElasticApmAgent.flushLogRecords()
      returned.signal()
      let events = try XCTUnwrap(logs.waitForExport())
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(events[0].eventName, "session.start")
      XCTAssertEqual(events[0].attributes["session.id"], .string(session.id))
      let persisted = expectation(description: "defaults writes finish")
      manager.storageQueue.async { persisted.fulfill() }
      wait(for: [checked, persisted], timeout: 10)
      XCTAssertEqual(observed.wait(timeout: .now()), .success)
    }
  }

  private func withPublicAgent(
    logs: WaitingLogRecordExporter, _ body: (SessionManager) throws -> Void
  ) throws {
    let previousAgent = ElasticApmAgent.shared()
    let previousTracer = OpenTelemetry.instance.tracerProvider
    let previousLogger = OpenTelemetry.instance.loggerProvider
    let previousMeter = OpenTelemetry.instance.meterProvider
    let previousRecording = CentralConfig().config
    CentralConfig().config = nil
    let manager = SessionManager.instance
    let idleClock = NTPClockSynchronizer(transport: nil)
    var configuration = AgentConfigBuilder().withExportUrl(URL(string: "http://127.0.0.1:9")!).build()
    configuration.logFilters = [SignalFilter<ReadableLogRecord> { record in
      if record.eventName == "session.start", record.attributes["session.previous_id"] != nil {
        ElasticApmAgent.flushLogRecords()
      }
      return true
    }]
    ElasticApmAgent.start(
      with: configuration,
      InstrumentationConfigBuilder().withCrashReporting(false)
        .withURLSessionInstrumentation(false).withViewControllerInstrumentation(false)
        .withSystemMetrics(false).withLifecycleEvents(false).build(),
      clockSynchronizer: idleClock,
      exporters: .init(
        metric: WaitingMetricExporter(numberToWaitFor: 1),
        trace: WaitingSpanExporter(numberToWaitFor: 1), log: logs))
    let agent = try XCTUnwrap(ElasticApmAgent.shared())
    defer {
      _ = agent.openTelemetry.logRecordProcessor?.shutdown()
      (OpenTelemetry.instance.tracerProvider as? TracerProviderSdk)?.shutdown()
      _ = (OpenTelemetry.instance.meterProvider as? MeterProviderSdk)?.shutdown()
      ElasticApmAgent.instance = previousAgent
      OpenTelemetry.registerTracerProvider(tracerProvider: previousTracer)
      OpenTelemetry.registerLoggerProvider(loggerProvider: previousLogger)
      OpenTelemetry.registerMeterProvider(meterProvider: previousMeter)
      CentralConfig().config = previousRecording
    }
    try body(manager)
  }

  func testRotatingLogRerollsRegisteredSamplerBeforeReturning() throws {
    let manager = SessionManager.instance
    manager.storageQueue.sync {}
    let sampler = SessionSampler { 0.0 }
    let spans = WaitingSpanExporter(numberToWaitFor: 1)
    let tracerProvider = TracerProviderBuilder().with(sampler: sampler)
      .add(spanProcessor: ElasticSpanProcessor(
        spanExporter: spans, agentConfiguration: AgentConfiguration())).build()
    let logProcessor = ElasticLogRecordProcessor(
      logRecordExporter: WaitingLogRecordExporter(numberToWaitFor: 1),
      configuration: AgentConfiguration())
    let loggerProvider = LoggerProviderBuilder().with(processors: [logProcessor]).build()
    defer {
      tracerProvider.shutdown()
      _ = logProcessor.shutdown()
    }
    let tracer = tracerProvider.get(instrumentationName: "session-sampling-tests")
    let first = tracer.spanBuilder(spanName: "before-rotation").setNoParent().startSpan()
    XCTAssertTrue(first.isRecording)
    first.end()
    let previousId = manager.session(false)

    let queueBlocked = expectation(description: "persistence is held")
    let releaseQueue = DispatchSemaphore(value: 0)
    manager.storageQueue.async {
      queueBlocked.fulfill()
      releaseQueue.wait()
    }
    wait(for: [queueBlocked], timeout: 2)
    defer { releaseQueue.signal() }
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    loggerProvider.loggerBuilder(instrumentationScopeName: "session-sampling-tests").build()
      .logRecordBuilder().setEventName("rotate-session").emit()
    XCTAssertNotEqual(manager.session(false), previousId)
    let next = tracer.spanBuilder(spanName: "after-rotation").setNoParent().startSpan()
    XCTAssertFalse(next.isRecording)
    next.end()
    tracerProvider.forceFlush()
    XCTAssertEqual(try XCTUnwrap(spans.waitForExport()).count, 1)
  }

}

private final class SessionTestClock: Clock {
  var now: Date

  init(now: Date) {
    self.now = now
  }
}
