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
  static let sessionStartTimeKey = "elastic.session.start_time"
  static let sessionPreviousIdKey = "elastic.session.previous_id"
  static let sessionStartEventName = "session.start"
  static let sessionTimeout: TimeInterval = 30 * 60
  static let sessionMaximumLifetime: TimeInterval = 4 * 60 * 60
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
  }

  private let defaults: UserDefaults
  private let now: () -> Date
  private let lock = NSLock()
  // Persistence and notifications can invoke observers. They never hold the state lock.
  let storageQueue = DispatchQueue(label: "co.elastic.session.storage")
  private var current: Session
  private var lastUpdated: Date
  private var startedAt: Date
  private var pendingStarts = [Session]()
  private var eventLogger: OpenTelemetryApi.Logger?

  init(
    userDefaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init
  ) {
    defaults = userDefaults
    self.now = now
    let id = userDefaults.string(forKey: Self.sessionIdKey)
      .flatMap(UUID.init(uuidString:))?.uuidString
    current = Session(
      id: id ?? UUID().uuidString,
      previousId: userDefaults.string(forKey: Self.sessionPreviousIdKey))
    lastUpdated = Date(timeIntervalSince1970:
      (userDefaults.object(forKey: Self.sessionTimerKey) as? TimeInterval)
        ?? Date.distantPast.timeIntervalSince1970)
    startedAt = Date(timeIntervalSince1970:
      (userDefaults.object(forKey: Self.sessionStartTimeKey) as? TimeInterval)
        ?? Date.distantPast.timeIntervalSince1970)
    if id == nil || !isValid() {
      // An absent installation has no predecessor; an expired saved session does.
      let previousId = id
      current = Session(id: UUID().uuidString, previousId: previousId)
      lastUpdated = now()
      startedAt = lastUpdated
      persist()
      notify(current, at: lastUpdated)
    }
  }

  public func session(_ update: Bool = true) -> String {
    snapshot(update).id
  }

  func snapshot(_ update: Bool = true) -> Session {
    let date = now()
    lock.lock()
    var rotated = false
    if update {
      if !isValid(at: date) {
        rotate(at: date)
        rotated = true
      } else {
        lastUpdated = date
        persistTimer()
      }
    }
    let session = current
    lock.unlock()
    if rotated {
      notify(session, at: date)
    }
    return session
  }

  func appendingSession(to attributes: [String: AttributeValue]) -> [String: AttributeValue] {
    guard attributes[SemanticConventions.Session.id.rawValue] == nil else { return attributes }
    var result = attributes
    result.removeValue(forKey: SemanticConventions.Session.previousId.rawValue)
    result.merge(snapshot().attributes) { _, session in session }
    return result
  }

  public func updateTimeout() {
    let date = now()
    lock.lock()
    lastUpdated = date
    persistTimer()
    lock.unlock()
  }

  func refreshSession() {
    let date = now()
    lock.lock()
    rotate(at: date)
    let session = current
    lock.unlock()
    notify(session, at: date)
  }

  func isValid() -> Bool {
    let date = now()
    lock.lock()
    defer { lock.unlock() }
    return isValid(at: date)
  }

  // Requires the state lock after initialization.
  private func isValid(at date: Date) -> Bool {
    abs(lastUpdated.timeIntervalSince(date)) < Self.sessionTimeout
      && date.timeIntervalSince(startedAt) < Self.sessionMaximumLifetime
  }

  // Requires the state lock after initialization.
  private func rotate(at date: Date) {
    current = Session(id: UUID().uuidString, previousId: current.id)
    lastUpdated = date
    startedAt = date
    persist()
  }

  private func persist() {
    let session = current
    let start = startedAt
    storageQueue.async { [defaults] in
      defaults.set(session.id, forKey: Self.sessionIdKey)
      defaults.set(session.previousId, forKey: Self.sessionPreviousIdKey)
      defaults.set(start.timeIntervalSince1970, forKey: Self.sessionStartTimeKey)
    }
    persistTimer()
  }

  private func persistTimer() {
    let date = lastUpdated
    storageQueue.async { [defaults] in
      defaults.set(date.timeIntervalSince1970, forKey: Self.sessionTimerKey)
    }
  }

  func startEvents(logger: OpenTelemetryApi.Logger) {
    lock.lock()
    eventLogger = logger
    let starts = pendingStarts
    pendingStarts.removeAll()
    lock.unlock()
    for session in starts {
      emitStart(session, logger: logger)
    }
  }

  private func emitStart(_ session: Session, logger: OpenTelemetryApi.Logger) {
    logger.logRecordBuilder()
      .setEventName(Self.sessionStartEventName)
      .setAttributes(session.attributes)
      .emit()
  }

  private func notify(_ session: Session, at date: Date) {
    // The sampler must re-roll before the rotating caller can start another span.
    NotificationCenter.default.post(
      name: .elasticSessionManagerDidRefreshSession, object: self,
      userInfo: ["id": UUID(uuidString: session.id)!, "lastUpdated": date])
    lock.lock()
    let logger = eventLogger
    if logger == nil {
      pendingStarts.append(session)
    }
    lock.unlock()
    if let logger {
      emitStart(session, logger: logger)
    }
  }
}
