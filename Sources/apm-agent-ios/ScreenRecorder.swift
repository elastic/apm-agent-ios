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

import Atomics
import Foundation
import OpenTelemetryApi

/// Records the process-wide screen from any thread.
public protocol ScreenRecorder {
  func setCurrentScreen(_ name: String)
  /// Call end() once the screen has appeared; an open load becomes the parent of unrelated spans.
  func startScreenLoad(_ name: String) -> ScreenLoad
}

/// Call end() once the screen has appeared; an open load becomes the parent of unrelated spans.
/// Ends its own load exactly once. Calls are safe from any thread.
public protocol ScreenLoad {
  func end()
}

final class DefaultScreenRecorder: ScreenRecorder {
  static let shared = DefaultScreenRecorder()
  private let lock = NSLock()
  private let screen = ManagedAtomic<ScreenName?>(nil)
  private let load = ManagedAtomic<RecordedScreenLoad?>(nil)
  private var generation = UUID()
  static let savedScreenKey = "elastic.last.screen.name"
  #if !os(watchOS)
  private let defaults: UserDefaults
  private let persistenceQueue = DispatchQueue(label: "co.elastic.screen.persistence")
  private var saveRevision: UInt64 = 0
  private var saveScheduled = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }
  #endif

  var currentScreen: String? {
    screen.load(ordering: .acquiring)?.value
  }

  var loadContext: SpanContext? {
    load.load(ordering: .acquiring)?.openContext
  }

  @discardableResult
  func beginRun() -> String? {
    // Startup consumes the preceding process's value before providers or strategies start.
    #if !os(watchOS)
    let previousScreen = defaults.string(forKey: Self.savedScreenKey)
    defaults.removeObject(forKey: Self.savedScreenKey)
    #else
    let previousScreen: String? = nil
    #endif
    lock.lock()
    let previous = load.exchange(nil, ordering: .acquiringAndReleasing)
    generation = UUID()
    updateScreenLocked(nil)
    lock.unlock()
    previous?.end()
    return previousScreen
  }

  func setCurrentScreen(_ name: String) {
    lock.lock()
    updateScreenLocked(name)
    lock.unlock()
  }

  private func updateScreenLocked(_ name: String?) {
    guard screen.load(ordering: .relaxed)?.value != name else { return }
    screen.store(name.map(ScreenName.init), ordering: .releasing)
    #if !os(watchOS)
    saveRevision &+= 1
    if !saveScheduled {
      saveScheduled = true
      persistenceQueue.async { self.saveScreen() }
    }
    #endif
  }

  #if !os(watchOS)
  private func saveScreen() {
    lock.lock()
    let snapshot = currentScreen
    let revision = saveRevision
    lock.unlock()
    // UserDefaults observers can call back into telemetry; never hold the state lock here.
    defaults.set(snapshot, forKey: Self.savedScreenKey)
    lock.lock()
    if revision == saveRevision {
      saveScheduled = false
    } else {
      // Coalesce updates while a write is in flight, keeping the pending work bounded.
      persistenceQueue.async { self.saveScreen() }
    }
    lock.unlock()
  }
  #endif

  func startScreenLoad(_ name: String) -> ScreenLoad {
    let token = UUID()
    lock.lock()
    let previous = load.exchange(nil, ordering: .acquiringAndReleasing)
    generation = token
    updateScreenLocked(name)
    lock.unlock()

    // Span creation and end can invoke application interceptors; neither runs under our lock.
    previous?.end()
    let span = OpenTelemetry.instance.tracerProvider
      .get(instrumentationName: "ScreenTracking")
      .spanBuilder(spanName: "elastic.app.screen.load")
      .setNoParent()
      .setAttribute(key: "app.screen.name", value: name)
      .startSpan()
    let next = RecordedScreenLoad(span: span)
    lock.lock()
    let stillCurrent = generation == token
    if stillCurrent { load.store(next, ordering: .releasing) }
    lock.unlock()
    // Another load can supersede this one while its span is being created.
    if !stillCurrent { next.end() }
    return next
  }
}

// Atomic references own immutable values so readers never acquire the writer lock.
private final class ScreenName: AtomicReference {
  let value: String
  init(_ value: String) { self.value = value }
}

private final class RecordedScreenLoad: ScreenLoad, AtomicReference {
  private let active: ManagedAtomic<ActiveSpan?>

  init(span: Span) {
    active = ManagedAtomic(ActiveSpan(span))
  }

  var openContext: SpanContext? {
    active.load(ordering: .acquiring)?.context
  }

  func end() {
    // Detach before ending: no reader can select this load after end() returns,
    // and callbacks from ending the span run outside writer serialization.
    let ended = active.exchange(nil, ordering: .acquiringAndReleasing)
    ended?.span.end()
  }

  private final class ActiveSpan: AtomicReference {
    let span: Span
    let context: SpanContext

    init(_ span: Span) {
      self.span = span
      context = span.context
    }
  }
}
