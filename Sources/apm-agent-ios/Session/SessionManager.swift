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

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

extension Notification.Name {
  public static let elasticSessionManagerDidRefreshSession = Notification.Name(
    "elasticSessionManagerDidRefreshSession")
}

public class SessionManager {
  static let sessionIdKey = "elastic.session.id"
  static let sessionTimerKey = "elastic.session.timer"
  static let sessionPreviousIdKey = "elastic.session.previous_id"
  static let sessionStartEventName = "session.start"
  static let sessionTimeout: TimeInterval = 30 * 60
  public static var instance = SessionManager()

  struct Session {
    let id: String
    let previousId: String?

    var attributes: [String: AttributeValue] {
      var attributes: [String: AttributeValue] = [SemanticConventions.Session.id.rawValue: .string(id)]
      if let previousId {
        attributes[SemanticConventions.Session.previousId.rawValue] = .string(previousId)
      }
      return attributes
    }

    func appending(to attributes: [String: AttributeValue]) -> [String: AttributeValue] {
      var result = attributes
      result.removeValue(forKey: SemanticConventions.Session.previousId.rawValue)
      result.merge(self.attributes) { _, session in session }
      return result
    }
  }

  private let defaults: UserDefaults
  private let now: () -> Date
  private let clock: Clock
  private let lock = NSLock()
  // Persistence and notifications can invoke observers. They never hold the state lock.
  let storageQueue = DispatchQueue(label: "co.elastic.session.storage")
  // Flushing starts must not wait for defaults observers on the storage queue.
  let eventQueue = DispatchQueue(label: "co.elastic.session.events")
  private let eventQueueKey = DispatchSpecificKey<Void>()
  private var current: Session
  private var lastUpdated: Date
  // Accessed only on eventQueue, including startup before a logger exists.
  private struct SessionStart {
    let session: Session
    let timestamp: Date
  }
  private var pendingStarts = [SessionStart]()
  private var eventLogger: OpenTelemetryApi.Logger?

  init(
    userDefaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init,
    clock: Clock = NTPClock()
  ) {
    defaults = userDefaults
    self.now = now
    self.clock = clock
    eventQueue.setSpecific(key: eventQueueKey, value: ())
    let id = userDefaults.string(forKey: Self.sessionIdKey)
      .flatMap(UUID.init(uuidString:))?.uuidString
    current = Session(
      id: id ?? UUID().uuidString,
      previousId: userDefaults.string(forKey: Self.sessionPreviousIdKey))
    lastUpdated = Date(timeIntervalSince1970:
      (userDefaults.object(forKey: Self.sessionTimerKey) as? TimeInterval)
        ?? Date.distantPast.timeIntervalSince1970)
    if id == nil || !isValid() {
      // An absent installation has no predecessor; an expired saved session does.
      let previousId = id
      current = Session(id: UUID().uuidString, previousId: previousId)
      lastUpdated = now()
      persist()
      notify(current, at: lastUpdated, timestamp: clock.now)
    }
  }

  public func session(_ update: Bool = true) -> String {
    snapshot(update).id
  }

  func snapshot(_ update: Bool = true) -> Session {
    let date = now()
    let timestamp = clock.now
    lock.lock()
    var rotated = false
    if update {
      if abs(lastUpdated.timeIntervalSince(date)) >= Self.sessionTimeout {
        rotate(at: date)
        rotated = true
      } else {
        lastUpdated = date
        persist()
      }
    }
    let session = current
    lock.unlock()
    if rotated {
      notify(session, at: date, timestamp: timestamp)
    }
    return session
  }

  public func updateTimeout() {
    let date = now()
    lock.lock()
    lastUpdated = date
    persist()
    lock.unlock()
  }

  func refreshSession() {
    let date = now()
    let timestamp = clock.now
    lock.lock()
    rotate(at: date)
    let session = current
    lock.unlock()
    notify(session, at: date, timestamp: timestamp)
  }

  func isValid() -> Bool {
    let date = now()
    lock.lock()
    defer { lock.unlock() }
    return abs(lastUpdated.timeIntervalSince(date)) < Self.sessionTimeout
  }

  // Requires the state lock after initialization.
  private func rotate(at date: Date) {
    current = Session(id: UUID().uuidString, previousId: current.id)
    lastUpdated = date
    persist()
  }

  private func persist() {
    let session = current
    let date = lastUpdated
    storageQueue.async { [defaults] in
      defaults.set(session.id, forKey: Self.sessionIdKey)
      defaults.set(session.previousId, forKey: Self.sessionPreviousIdKey)
      defaults.set(date.timeIntervalSince1970, forKey: Self.sessionTimerKey)
    }
  }

  func startEvents(logger: OpenTelemetryApi.Logger) {
    eventQueue.async { [self] in
      eventLogger = logger
      let starts = pendingStarts
      pendingStarts.removeAll()
      for session in starts {
        emitStart(session)
      }
    }
  }

  func flushSessionStarts() {
    // Filters may flush reentrantly while this queue is already emitting a start.
    guard DispatchQueue.getSpecific(key: eventQueueKey) == nil else { return }
    eventQueue.sync {}
  }

  private func emitStart(_ start: SessionStart) {
    guard let eventLogger else {
      pendingStarts.append(start)
      return
    }
    eventLogger.logRecordBuilder()
      .setEventName(Self.sessionStartEventName)
      .setTimestamp(start.timestamp)
      .setAttributes(start.session.attributes)
      .emit()
  }

  private func notify(_ session: Session, at date: Date, timestamp: Date) {
    // The sampler must re-roll before the rotating caller can start another span.
    NotificationCenter.default.post(
      name: .elasticSessionManagerDidRefreshSession, object: self,
      userInfo: ["id": UUID(uuidString: session.id)!, "lastUpdated": date])
    let start = SessionStart(session: session, timestamp: timestamp)
    eventQueue.async { [self] in emitStart(start) }
  }
}
