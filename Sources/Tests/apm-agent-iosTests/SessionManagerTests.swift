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
    date = Date()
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

  func testPairSurvivesRelaunchAndHasNoPreviousAgeCutoff() {
    let first = SessionManager.instance.session()
    date.addTimeInterval(48 * 60 * 60)
    let next = SessionManager.instance.snapshot()
    SessionManager.instance.storageQueue.sync {}
    let restored = SessionManager(userDefaults: defaults, now: { self.date })
    XCTAssertEqual(restored.snapshot(false).id, next.id)
    XCTAssertEqual(restored.snapshot(false).previousId, first)
  }

  func testLegacySessionIsRestoredAndBecomesPredecessor() {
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
    manager.storageQueue.sync {}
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
    restored.storageQueue.sync {}
    _ = processor.forceFlush()
    XCTAssertNil(logs.waitForExport(timeout: 0.05))
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    let next = restored.snapshot()
    restored.storageQueue.sync {}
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
    var didNotify = false
    let observation = NotificationCenter.default.addObserver(
      forName: .elasticSessionManagerDidRefreshSession, object: nil, queue: nil
    ) { notification in
      guard notification.object as? SessionManager === manager else { return }
      XCTAssertEqual(manager.session(false), (notification.userInfo?["id"] as? UUID)?.uuidString)
      didNotify = true
    }
    defer { NotificationCenter.default.removeObserver(observation) }
    var configuration = AgentConfiguration()
    configuration.logFilters = [SignalFilter<ReadableLogRecord> { record in
      if record.attributes["session.previous_id"] != nil {
        XCTAssertTrue(didNotify)
      }
      return true
    }]
    let processor = ElasticLogRecordProcessor(logRecordExporter: logs, configuration: configuration)
    let provider = LoggerProviderBuilder().with(processors: [processor]).build()
    defer { _ = processor.shutdown() }
    manager.startEvents(logger: provider.loggerBuilder(instrumentationScopeName: "session-tests").build())
    manager.storageQueue.sync {}
    _ = processor.forceFlush()
    _ = logs.waitForExport()
    date.addTimeInterval(SessionManager.sessionTimeout + 1)
    DispatchQueue.concurrentPerform(iterations: 100) { _ in _ = manager.session() }
    manager.storageQueue.sync {}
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
    manager.storageQueue.sync {}
    logger.logRecordBuilder().setEventName("app-event").emit()
    _ = processor.forceFlush()
    let events = try XCTUnwrap(logs.waitForExport())
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].eventName, "app-event")
  }

}
