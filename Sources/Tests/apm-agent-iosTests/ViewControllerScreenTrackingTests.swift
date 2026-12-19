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

#if os(iOS)
import OpenTelemetryApi
import OpenTelemetrySdk
import SwiftUI
import UIKit
import XCTest

@testable import ElasticApm

@MainActor
final class ViewControllerScreenTrackingTests: XCTestCase {
  func testNavigationDestinationLoadsOnceAndReturningMakesItCurrent() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let navigation = UINavigationController()
    let destination = CartController()
    navigation.pushViewController(destination, animated: false)
    navigation.loadViewIfNeeded()
    destination.loadViewIfNeeded()
    harness.tracer.spanBuilder(spanName: "loading").startSpan().end()
    let during = try harness.spans()
    XCTAssertEqual(during.map(\.name), ["loading"])
    appear(destination)
    let loads = try harness.spans()
    XCTAssertEqual(loads.count, 1)
    XCTAssertEqual(loads.first?.name, "elastic.app.screen.load")
    XCTAssertEqual(loads.first?.attributes["app.screen.name"], .string("CartController"))
    XCTAssertEqual(during.first?.parentSpanId, loads.first?.spanId)
    destination.beginAppearanceTransition(false, animated: false)
    destination.endAppearanceTransition()
    DefaultScreenRecorder.shared.setCurrentScreen("Other")
    appear(destination)
    try assertCurrent("CartController", harness)
  }

  func testEmbeddedChildrenAreExcludedAndTabDestinationsAreScreens() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let parent = CartController()
    let embedded = DetailController()
    parent.addChild(embedded)
    parent.loadViewIfNeeded()
    embedded.loadViewIfNeeded()
    appear(embedded)
    appear(parent)
    let embeddedLoads = try harness.spans()
    XCTAssertEqual(embeddedLoads.count, 1)
    XCTAssertEqual(embeddedLoads.first?.attributes["app.screen.name"], .string("CartController"))

    let tabs = UITabBarController()
    let first = CartController()
    let second = DetailController()
    tabs.setViewControllers([first, second], animated: false)
    tabs.loadViewIfNeeded()
    first.loadViewIfNeeded()
    appear(first)
    second.loadViewIfNeeded()
    appear(second)
    let tabLoads = try harness.spans()
    XCTAssertEqual(tabLoads.count, 2)
    XCTAssertEqual(Set(tabLoads.compactMap { $0.attributes["app.screen.name"]?.description }),
                   ["CartController", "DetailController"])
    XCTAssertTrue(tabLoads.allSatisfy { $0.name == "elastic.app.screen.load" })
  }

  func testPreloadedDestinationBecomesCurrentAtAppearance() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let preloaded = CartController()
    preloaded.loadViewIfNeeded()
    let other = DetailController()
    other.loadViewIfNeeded()
    appear(other)
    XCTAssertEqual(try harness.spans().count, 2)
    appear(preloaded)
    try assertCurrent("CartController", harness)
  }

  func testDismissingSheetNavigationControllerRestoresCoveredScreen() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let covered = CartController()
    let navigation = UINavigationController(rootViewController: covered)
    let tabs = UITabBarController()
    tabs.setViewControllers([navigation], animated: false)
    tabs.loadViewIfNeeded()
    navigation.loadViewIfNeeded()
    covered.loadViewIfNeeded()
    appear(covered)
    let content = DetailController()
    let sheet = DismissibleNavigationController(rootViewController: content)
    sheet.testPresenter = tabs
    sheet.modalPresentationStyle = .pageSheet
    sheet.loadViewIfNeeded()
    content.loadViewIfNeeded()
    appear(content)
    let loads = try harness.spans()
    XCTAssertEqual(loads.count, 2)
    XCTAssertTrue(loads.allSatisfy { $0.name == "elastic.app.screen.load" })
    try assertCurrent("DetailController", harness)

    withExtendedLifetime((covered, tabs, sheet)) {
      sheet.dismissalInProgress = true
      content.beginAppearanceTransition(false, animated: false)
      content.endAppearanceTransition()
    }
    try assertCurrent("CartController", harness)
  }

  func testDismissingSheetDoesNotOverwriteLaterTrackedSelection() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let covered = CartController()
    covered.loadViewIfNeeded()
    appear(covered)
    let content = DetailController()
    let sheet = DismissibleNavigationController(rootViewController: content)
    sheet.testPresenter = covered
    sheet.modalPresentationStyle = .pageSheet
    sheet.loadViewIfNeeded()
    content.loadViewIfNeeded()
    appear(content)
    XCTAssertEqual(try harness.spans().count, 2)
    try assertCurrent("DetailController", harness)
    let later = LaterController()
    later.loadViewIfNeeded()
    appear(later)
    XCTAssertEqual(try harness.spans().count, 1)
    try assertCurrent("LaterController", harness)

    withExtendedLifetime((covered, later, sheet)) {
      sheet.dismissalInProgress = true
      content.beginAppearanceTransition(false, animated: false)
      content.endAppearanceTransition()
    }
    try assertCurrent("LaterController", harness)
  }

  func testDismissingSheetAfterNavigationRestoresCoveredScreen() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let covered = CartController()
    covered.loadViewIfNeeded()
    appear(covered)
    let content = DetailController()
    let sheet = DismissibleNavigationController(rootViewController: content)
    sheet.testPresenter = covered
    sheet.modalPresentationStyle = .pageSheet
    sheet.loadViewIfNeeded()
    content.loadViewIfNeeded()
    appear(content)
    XCTAssertEqual(try harness.spans().count, 2)
    content.beginAppearanceTransition(false, animated: false)
    content.endAppearanceTransition()
    let pushed = LaterController()
    sheet.pushViewController(pushed, animated: false)
    pushed.loadViewIfNeeded()
    appear(pushed)
    let loads = try harness.spans()
    XCTAssertEqual(loads.count, 1)
    XCTAssertEqual(loads.first?.name, "elastic.app.screen.load")
    try assertCurrent("LaterController", harness)

    withExtendedLifetime((covered, content, sheet)) {
      sheet.dismissalInProgress = true
      pushed.beginAppearanceTransition(false, animated: false)
      pushed.endAppearanceTransition()
    }
    try assertCurrent("CartController", harness)
  }

  func testDeallocatingNeverShownControllerExportsItsLoadAndClearsParent() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    weak var released: CartController?
    autoreleasepool {
      let controller = CartController()
      released = controller
      controller.loadViewIfNeeded()
      withExtendedLifetime(controller) {
        harness.tracer.spanBuilder(spanName: "during").startSpan().end()
      }
    }
    XCTAssertNil(released)
    harness.tracer.spanBuilder(spanName: "after").startSpan().end()
    let spans = try harness.spans()
    let loads = spans.filter { $0.name == "elastic.app.screen.load" }
    XCTAssertEqual(loads.count, 1)
    let load = try XCTUnwrap(loads.first)
    XCTAssertEqual(load.attributes["app.screen.name"], .string("CartController"))
    XCTAssertEqual(spans.count, 3)
    XCTAssertEqual(spans.first { $0.name == "during" }?.parentSpanId, load.spanId)
    XCTAssertNil(spans.first { $0.name == "after" }?.parentSpanId)
  }

  func testDeallocatingSupersededControllerLeavesNewerLoadOpen() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start()
    let newer = DetailController()
    weak var released: CartController?
    autoreleasepool {
      let older = CartController()
      released = older
      older.loadViewIfNeeded()
      withExtendedLifetime(older) {
        newer.loadViewIfNeeded()
      }
    }
    XCTAssertNil(released)
    harness.tracer.spanBuilder(spanName: "during-newer").startSpan().end()
    let during = try harness.spans()
    XCTAssertEqual(during.count, 2)
    let superseded = during.filter { $0.name == "elastic.app.screen.load" }
    XCTAssertEqual(superseded.count, 1)
    XCTAssertEqual(superseded.first?.attributes["app.screen.name"], .string("CartController"))

    appear(newer)
    harness.tracer.spanBuilder(spanName: "after-newer").startSpan().end()
    let finished = try harness.spans()
    XCTAssertEqual(finished.count, 2)
    let load = try XCTUnwrap(finished.first { $0.name == "elastic.app.screen.load" })
    XCTAssertEqual(load.attributes["app.screen.name"], .string("DetailController"))
    XCTAssertEqual(during.first { $0.name == "during-newer" }?.parentSpanId, load.spanId)
    XCTAssertNil(finished.first { $0.name == "after-newer" }?.parentSpanId)
  }

  func testResolverRenamesExcludesResolvesOnceAndFallsBack() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    var resolutions = 0
    start(ViewControllerScreenTrackingStrategy { controller in
      resolutions += 1
      if controller is CartController { return "Basket" }
      if controller is ExcludedController { return nil }
      return ViewControllerScreenTrackingStrategy.defaultResolver(controller)
    })
    let renamed = CartController()
    renamed.loadViewIfNeeded()
    renamed.viewDidLoad()
    appear(renamed)
    let excluded = ExcludedController()
    excluded.loadViewIfNeeded()
    appear(excluded)
    let fallback = DetailController()
    fallback.loadViewIfNeeded()
    appear(fallback)
    let loads = try harness.spans()
    XCTAssertEqual(loads.count, 2)
    XCTAssertEqual(Set(loads.compactMap { $0.attributes["app.screen.name"]?.description }),
                   ["Basket", "DetailController"])
    XCTAssertEqual(resolutions, 3)
    XCTAssertNil(ViewControllerScreenTrackingStrategy.defaultResolver(UIViewController()))
    XCTAssertNil(ViewControllerScreenTrackingStrategy.defaultResolver(UIHostingController(rootView: Text("Screen"))))
    for controller in [UINavigationController(), UITabBarController(),
                       UISplitViewController(), UIPageViewController()] {
      XCTAssertNil(ViewControllerScreenTrackingStrategy.defaultResolver(controller))
    }
  }

  func testNilStrategyDisablesDetectionAndManualRecorderStillWorks() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start(nil)
    let destination = CartController()
    destination.loadViewIfNeeded()
    appear(destination)
    DefaultScreenRecorder.shared.setCurrentScreen("Manual")
    try assertCurrent("Manual", harness)
  }

  func testCustomStrategyReceivesTheRecorderAndExportsItsScreen() throws {
    let harness = ScreenLoadTelemetryHarness()
    defer { finish(harness) }
    start(ManualStrategy())
    try assertCurrent("Custom", harness)
  }

  private func start(_ strategy: ScreenTrackingStrategy? = InstrumentationConfiguration().screenTrackingStrategy) {
    let configuration = AgentConfigBuilder().withExportUrl(URL(string: "https://unused.invalid")!).build()
    let instrumentation = InstrumentationConfigBuilder()
      .withScreenTrackingStrategy(strategy)
      .withSystemMetrics(false).withLifecycleEvents(false).withURLSessionInstrumentation(false).build()
    InstrumentationWrapper(config: AgentConfigManager(
      resource: Resource(), config: configuration, instrumentationConfig: instrumentation)).initalize()
  }

  private func appear(_ controller: UIViewController) {
    controller.beginAppearanceTransition(true, animated: false)
    controller.endAppearanceTransition()
  }

  private func assertCurrent(_ name: String, _ harness: ScreenLoadTelemetryHarness) throws {
    harness.tracer.spanBuilder(spanName: "current").startSpan().end()
    let logger = OpenTelemetry.instance.loggerProvider.loggerBuilder(instrumentationScopeName: "screen-test").build()
    logger.logRecordBuilder().setEventName("current").emit()
    harness.initializer.flushLogRecords()
    let spans = try harness.spans()
    XCTAssertEqual(spans.map(\.name), ["current"])
    XCTAssertEqual(spans.first?.attributes["app.screen.name"], .string(name))
    XCTAssertEqual(try XCTUnwrap(harness.logExporter.waitForExport()?.first).attributes["app.screen.name"], .string(name))
  }

  private func finish(_ harness: ScreenLoadTelemetryHarness) {
    ViewControllerScreenTrackingStrategy.disable()
    harness.shutdown()
  }
}

private final class CartController: UIViewController {}
private final class DetailController: UIViewController {}
private final class LaterController: UIViewController {}
private final class ExcludedController: UIViewController {}
private final class DismissibleNavigationController: UINavigationController {
  var dismissalInProgress = false
  weak var testPresenter: UIViewController?
  override var isBeingDismissed: Bool { dismissalInProgress }
  override var presentingViewController: UIViewController? { testPresenter }
}
private struct ManualStrategy: ScreenTrackingStrategy {
  func start(recorder: ScreenRecorder) { recorder.setCurrentScreen("Custom") }
}
#endif
