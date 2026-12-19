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

  override func setUp() {
    suite = "SessionManagerTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)!
    original = SessionManager.instance
    date = Date(timeIntervalSince1970: 1_800_000_000)
    SessionManager.instance = SessionManager(userDefaults: defaults, now: { self.date })
  }

  override func tearDown() {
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

  func testActiveSessionRotatesOnceAtFourHours() throws {
    let manager = SessionManager.instance
    let first = manager.session()
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    let processor = ElasticLogRecordProcessor(
      logRecordExporter: logs, configuration: AgentConfiguration())
    let provider = LoggerProviderBuilder().with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    manager.startEvents(logger: provider.loggerBuilder(instrumentationScopeName: "session-tests").build())
    _ = processor.forceFlush()
    _ = try XCTUnwrap(logs.waitForExport())
    for _ in 0..<15 {
      date.addTimeInterval(15 * 60)
      XCTAssertEqual(manager.session(), first)
    }
    date.addTimeInterval(15 * 60 - 1)
    XCTAssertTrue(manager.isValid())
    XCTAssertEqual(manager.session(), first)
    let refreshed = expectation(description: "maximum lifetime refresh notification")
    refreshed.assertForOverFulfill = true
    let observation = NotificationCenter.default.addObserver(
      forName: .elasticSessionManagerDidRefreshSession, object: nil, queue: nil
    ) { notification in
      guard notification.object as? SessionManager === manager else { return }
      XCTAssertTrue(manager.isValid())
      refreshed.fulfill()
    }
    defer { NotificationCenter.default.removeObserver(observation) }
    date.addTimeInterval(1)
    XCTAssertFalse(manager.isValid())
    XCTAssertEqual(manager.session(false), first)
    DispatchQueue.concurrentPerform(iterations: 100) { _ in
      let next = manager.snapshot()
      XCTAssertNotEqual(next.id, first)
      XCTAssertEqual(next.previousId, first)
    }
    wait(for: [refreshed], timeout: 2)
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].eventName, "session.start")
    XCTAssertEqual(events[0].attributes["session.id"], .string(manager.session(false)))
    XCTAssertEqual(events[0].attributes["session.previous_id"], .string(first))
  }

  func testRelaunchPreservesStartTimeAndRotatesAtFourHours() {
    let manager = SessionManager.instance
    let first = manager.session()
    for _ in 0..<15 {
      date.addTimeInterval(15 * 60)
      XCTAssertEqual(manager.session(), first)
    }
    manager.storageQueue.sync {}
    date.addTimeInterval(15 * 60 - 1)
    let active = SessionManager(userDefaults: defaults, now: { self.date })
    SessionManager.instance = active
    XCTAssertEqual(active.session(), first)
    active.storageQueue.sync {}
    date.addTimeInterval(1)
    let expired = SessionManager(userDefaults: defaults, now: { self.date })
    SessionManager.instance = expired
    let next = expired.snapshot(false)
    XCTAssertNotEqual(next.id, first)
    XCTAssertEqual(next.previousId, first)
    XCTAssertTrue(expired.isValid())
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
    let next = restored.snapshot(false)
    XCTAssertNotEqual(next.id, id)
    XCTAssertEqual(next.previousId, id)
    XCTAssertEqual(restored.session(), next.id)
    restored.storageQueue.sync {}
    XCTAssertEqual(legacyDefaults.double(forKey: SessionManager.sessionStartTimeKey), date.timeIntervalSince1970)
    let relaunched = SessionManager(userDefaults: legacyDefaults, now: { self.date })
    XCTAssertEqual(relaunched.session(), next.id)
    XCTAssertEqual(relaunched.snapshot(false).previousId, id)
    relaunched.storageQueue.sync {}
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

  func testExportedSpansAndLogsKeepCallerSessionIdentity() throws {
    SessionManager.instance.refreshSession()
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
    let callerId = UUID().uuidString
    let callerPreviousId = UUID().uuidString
    for previousId in [nil, callerPreviousId] {
      let span = tracer.spanBuilder(spanName: previousId == nil ? "id-only" : "pair")
        .setAttribute(key: "session.id", value: callerId)
      var attributes: [String: AttributeValue] = ["session.id": .string(callerId)]
      if let previousId {
        span.setAttribute(key: "session.previous_id", value: previousId)
        attributes["session.previous_id"] = .string(previousId)
      }
      span.startSpan().end()
      logger.logRecordBuilder().setEventName(previousId == nil ? "id-only" : "pair")
        .setAttributes(attributes).emit()
    }
    provider.forceFlush()
    _ = logProcessor.forceFlush()
    let exportedSpans = try XCTUnwrap(spans.waitForExport())
    let exportedLogs = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(exportedSpans.count, 2)
    XCTAssertEqual(exportedLogs.count, 2)
    for name in ["id-only", "pair"] {
      for attributes in [
        try XCTUnwrap(exportedSpans.first { $0.name == name }).attributes,
        try XCTUnwrap(exportedLogs.first { $0.eventName == name }).attributes
      ] {
        XCTAssertEqual(attributes["session.id"], .string(callerId))
        XCTAssertEqual(attributes["session.previous_id"], name == "pair" ? .string(callerPreviousId) : nil)
      }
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
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    let second = manager.snapshot()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    let third = manager.snapshot()
    let logs = WaitingLogRecordExporter(numberToWaitFor: 3)
    let processor = ElasticLogRecordProcessor(
      logRecordExporter: logs, configuration: AgentConfiguration())
    let provider = LoggerProviderBuilder().with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    let logger = provider.loggerBuilder(instrumentationScopeName: "session-tests").build()
    manager.startEvents(logger: logger)
    manager.startEvents(logger: logger)
    _ = manager.session()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 3)
    for (event, session) in zip(events, [first, second, third]) {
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
    _ = processor.forceFlush()
    XCTAssertNil(logs.waitForExport(timeout: 0.05))
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    let next = restored.snapshot()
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
    _ = processor.forceFlush()
    _ = logs.waitForExport()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    DispatchQueue.concurrentPerform(iterations: 100) { _ in _ = manager.session() }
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
    logger.logRecordBuilder().setEventName("app-event").emit()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].eventName, "app-event")
  }

  func testSpanAndLogRotationsEachExportOneSessionStart() throws {
    let manager = SessionManager.instance
    let spans = WaitingSpanExporter(numberToWaitFor: 1)
    let logs = WaitingLogRecordExporter(numberToWaitFor: 1)
    let tracerProvider = TracerProviderBuilder().add(spanProcessor: ElasticSpanProcessor(
      spanExporter: spans, agentConfiguration: AgentConfiguration())).build()
    let logProcessor = ElasticLogRecordProcessor(
      logRecordExporter: logs, configuration: AgentConfiguration())
    let loggerProvider = LoggerProviderBuilder().with(processors: [logProcessor]).build()
    defer {
      tracerProvider.shutdown()
      _ = logProcessor.shutdown()
    }
    let tracer = tracerProvider.get(instrumentationName: "session-tests")
    let logger = loggerProvider.loggerBuilder(instrumentationScopeName: "session-tests").build()
    manager.startEvents(logger: logger)
    _ = logProcessor.forceFlush()
    XCTAssertEqual(try XCTUnwrap(logs.waitForExport()).count, 1)

    for trigger in ["span", "log"] {
      let previousId = manager.session(false)
      date.addTimeInterval(SessionManager.sessionTimeout + 1)
      if trigger == "span" {
        tracer.spanBuilder(spanName: "rotate-session").startSpan().end()
        tracerProvider.forceFlush()
        XCTAssertEqual(try XCTUnwrap(spans.waitForExport()).count, 1)
      } else {
        logger.logRecordBuilder().setEventName("rotate-session").emit()
      }
      _ = logProcessor.forceFlush()
      let records = try XCTUnwrap(logs.waitForExport())
      XCTAssertEqual(records.count, trigger == "span" ? 1 : 2)
      let starts = records.filter { $0.eventName == "session.start" }
      XCTAssertEqual(starts.count, 1)
      let start = try XCTUnwrap(starts.first)
      XCTAssertEqual(start.attributes["session.id"], .string(manager.session(false)))
      XCTAssertEqual(start.attributes["session.previous_id"], .string(previousId))
      XCTAssertNotEqual(start.attributes["session.id"], start.attributes["session.previous_id"])
    }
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
