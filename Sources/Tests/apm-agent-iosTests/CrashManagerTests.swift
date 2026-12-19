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

#if !os(watchOS) // Crash reporting is not supported on watchOS.
  import ElasticApmTestSupport
  import Foundation
  import OpenTelemetryApi
  import OpenTelemetrySdk
  import XCTest

  @testable import ElasticApm

  final class CrashManagerTests: XCTestCase {
    func testCrashEmissionUsesSavedScreenAndClearsItBetweenRuns() throws {
      let previousResource = UserDefaults.standard.data(forKey: CrashManager.lastResourceDefaultsKey)
      defer { UserDefaults.standard.set(previousResource, forKey: CrashManager.lastResourceDefaultsKey) }
      for legacy in [false, true] {
        let suite = "screen-crash-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousRun = DefaultScreenRecorder(defaults: defaults)
        XCTAssertNil(previousRun.beginRun())
        previousRun.setCurrentScreen("Cart")
        waitForSavedScreen("Cart", defaults: defaults)

        let nextRun = DefaultScreenRecorder(defaults: defaults)
        let crash = CrashManagerConfiguration()
        crash.screenName = nextRun.beginRun()
        XCTAssertNil(defaults.string(forKey: DefaultScreenRecorder.savedScreenKey))
        nextRun.setCurrentScreen("Launch")
        waitForSavedScreen("Launch", defaults: defaults)
        let exporter = WaitingLogRecordExporter(numberToWaitFor: 1)
        let manager = CrashManager(resource: Resource(), logExporter: exporter, useLegacyAttributeNames: legacy)
        manager.emitCrash(
          type: "SIGABRT", message: "signal", stacktrace: "crashed thread",
          observedTimestamp: Date(), configuration: crash)
        let record = try XCTUnwrap(exporter.waitForExport()?.first)
        XCTAssertEqual(record.attributes["app.screen.name"], .string("Cart"))
        XCTAssertEqual(record.eventName, legacy ? "crash" : "app.crash")

        let noScreenRun = DefaultScreenRecorder(defaults: defaults)
        XCTAssertEqual(noScreenRun.beginRun(), "Launch")
        let afterNoScreenRun = DefaultScreenRecorder(defaults: defaults)
        let noScreenCrash = CrashManagerConfiguration()
        noScreenCrash.screenName = afterNoScreenRun.beginRun()
        manager.emitCrash(
          type: "SIGABRT", message: nil, stacktrace: "crashed thread",
          observedTimestamp: Date(), configuration: noScreenCrash)
        let noScreenRecord = try XCTUnwrap(exporter.waitForExport()?.first)
        XCTAssertNil(noScreenRecord.attributes["app.screen.name"])
      }
    }

    func testCrashScreenCanBeReplacedOrRemovedBeforeFilteringAndExport() throws {
      let previousResource = UserDefaults.standard.data(forKey: CrashManager.lastResourceDefaultsKey)
      defer { UserDefaults.standard.set(previousResource, forKey: CrashManager.lastResourceDefaultsKey) }
      let crash = CrashManagerConfiguration()
      crash.screenName = "Checkout"
      crash.sessionId = "previous-session"

      for replacement: AttributeValue? in [.string("Shop"), nil] {
        let configuration = AgentConfigBuilder()
          .addLogRecordAttributeInterceptor(ClosureInterceptor<[String: AttributeValue]> { attributes in
            var result = attributes
            XCTAssertEqual(attributes["app.screen.name"], .string("Checkout"))
            result["app.screen.name"] = replacement
            return result
          })
          .addLogFilter { $0.attributes["app.screen.name"] == replacement }
          .build()
        let exporter = WaitingLogRecordExporter(numberToWaitFor: 1)
        let manager = CrashManager(
          resource: Resource(), logExporter: exporter,
          attributeInterceptor: configuration.logRecordAttributeInterceptor,
          logFilters: configuration.logFilters)
        manager.emitCrash(
          type: "SIGABRT", message: nil, stacktrace: "crashed thread",
          observedTimestamp: Date(), configuration: crash)

        let record = try XCTUnwrap(exporter.waitForExport()?.first)
        XCTAssertEqual(record.attributes["app.screen.name"], replacement)
        XCTAssertEqual(record.attributes["session.id"], .string("previous-session"))
      }
    }

    func testStartingALoadAlsoSavesItsScreen() throws {
      let suite = "screen-load-save-\(UUID().uuidString)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let recorder = DefaultScreenRecorder(defaults: defaults)
      recorder.beginRun()
      let load = recorder.startScreenLoad("Cart")
      load.end()
      waitForSavedScreen("Cart", defaults: defaults)
      let relaunched = DefaultScreenRecorder(defaults: defaults)
      XCTAssertEqual(relaunched.beginRun(), "Cart")
    }

    private func waitForSavedScreen(_ name: String, defaults: UserDefaults) {
      let saved = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in defaults.string(forKey: DefaultScreenRecorder.savedScreenKey) == name },
        object: nil)
      wait(for: [saved], timeout: 5)
    }

    func testCrashFiltersDropRejectedRecordsAndKeepAcceptedRecords() throws {
      let exporter = WaitingLogRecordExporter(numberToWaitFor: 1)
      let configuration = AgentConfigBuilder()
        .addLogFilter { $0.severity == .fatal }
        .addLogFilter { $0.body != .string("drop") }
        .build()
      let resource = Resource(attributes: ["service.name": .string("previous-launch")])
      let previousResource = UserDefaults.standard.data(forKey: CrashManager.lastResourceDefaultsKey)
      UserDefaults.standard.set(try JSONEncoder().encode(resource), forKey: CrashManager.lastResourceDefaultsKey)
      defer { UserDefaults.standard.set(previousResource, forKey: CrashManager.lastResourceDefaultsKey) }
      let manager = CrashManager(
        resource: Resource(), logExporter: exporter, logFilters: configuration.logFilters)
      let logger = manager.loggerProvider
        .loggerBuilder(instrumentationScopeName: CrashManager.instrumentationName)
        .setInstrumentationVersion(CrashManager.crashManagerVersion)
        .build()

      logger.logRecordBuilder().setEventName(manager.eventName)
        .setSeverity(.fatal).setBody(.string("drop")).emit()
      logger.logRecordBuilder().setEventName(manager.eventName)
        .setSeverity(.fatal).setBody(.string("keep")).emit()

      let records = try XCTUnwrap(exporter.waitForExport())
      XCTAssertEqual(records.count, 1)
      XCTAssertEqual(records.first?.body, .string("keep"))
      XCTAssertNil(exporter.waitForExport(timeout: 0.1))
    }

    func testAcceptedCrashRecordsAreUnchangedInDefaultAndLegacyModes() throws {
      let previousResource = UserDefaults.standard.data(forKey: CrashManager.lastResourceDefaultsKey)
      let centralConfig = CentralConfig()
      let previousConfig = centralConfig.config
      centralConfig.config = #"{"recording":"false"}"#
      XCTAssertFalse(centralConfig.data.recording)
      defer {
        UserDefaults.standard.set(previousResource, forKey: CrashManager.lastResourceDefaultsKey)
        centralConfig.config = previousConfig
      }
      let resource = Resource(attributes: ["service.name": .string("previous-launch")])

      for useLegacyNames in [false, true] {
        for useFilters in [false, true] {
          let exporter = WaitingLogRecordExporter(numberToWaitFor: 1)
          var filteredRecord: ReadableLogRecord?
          let filters: [SignalFilter<ReadableLogRecord>] = useFilters ? [
            SignalFilter { record in
              filteredRecord = record
              return true
            },
            SignalFilter { $0.severity == .fatal }
          ] : []
          UserDefaults.standard.set(try JSONEncoder().encode(resource), forKey: CrashManager.lastResourceDefaultsKey)
          let manager = CrashManager(
            resource: Resource(attributes: ["service.name": .string("current-launch")]),
            logExporter: exporter,
            useLegacyAttributeNames: useLegacyNames,
            logFilters: filters)
          let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
          let observedTimestamp = timestamp.addingTimeInterval(-30)
          let attributes: [String: AttributeValue] = [
            "exception.type": .string("SIGABRT"),
            "exception.message": .string("signal"),
            "exception.stacktrace": .string("crashed thread"),
            "session.id": .string("crash-time-session"),
            "network.connection.type": .string("wifi")
          ]
          manager.loggerProvider
            .loggerBuilder(instrumentationScopeName: CrashManager.instrumentationName)
            .setInstrumentationVersion(CrashManager.crashManagerVersion)
            .build().logRecordBuilder()
            .setEventName(manager.eventName).setSeverity(.fatal)
            .setTimestamp(timestamp).setObservedTimestamp(observedTimestamp)
            .setAttributes(attributes).emit()

          let record = try XCTUnwrap(exporter.waitForExport()?.first)
          XCTAssertEqual(record.resource, resource)
          XCTAssertEqual(record.eventName, useLegacyNames ? "crash" : "app.crash")
          XCTAssertEqual(record.timestamp, timestamp)
          XCTAssertEqual(record.observedTimestamp, observedTimestamp)
          XCTAssertEqual(record.severity, .fatal)
          XCTAssertEqual(record.attributes, attributes)
          XCTAssertNil(record.body)
          XCTAssertNil(record.spanContext)
          XCTAssertEqual(record.instrumentationScopeInfo.name, CrashManager.instrumentationName)
          XCTAssertEqual(record.instrumentationScopeInfo.version, CrashManager.crashManagerVersion)
          if useFilters {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            XCTAssertEqual(try encoder.encode(record), try encoder.encode(XCTUnwrap(filteredRecord)))
          }
        }
      }
    }

    func testDefaultCrashEventUsesCurrentName() {
      XCTAssertEqual(
        CrashManager.eventName(useLegacyAttributeNames: false),
        "app.crash"
      )
      XCTAssertNotEqual(
        CrashManager.eventName(useLegacyAttributeNames: false),
        "crash"
      )
    }

    func testLegacyCrashEventRestoresPreviousName() {
      XCTAssertEqual(
        CrashManager.eventName(useLegacyAttributeNames: true),
        "crash"
      )
      XCTAssertNotEqual(
        CrashManager.eventName(useLegacyAttributeNames: true),
        "app.crash"
      )
    }
  }
#else
  import XCTest

  final class CrashManagerTests: XCTestCase {
    func testUnsupportedPlatformReportsSkip() throws {
      throw XCTSkip("Crash reporting is not supported on watchOS.")
    }
  }
#endif
