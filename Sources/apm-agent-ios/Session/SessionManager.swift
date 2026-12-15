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

extension Notification.Name {
  public static let elasticSessionManagerDidRefreshSession = Notification.Name(
    "elasticSessionManagerDidRefreshSession")
}

public class SessionManager {
  static let sessionIdKey = "elastic.session.id"
  static let sessionTimerKey = "elastic.session.timer"
  static let sessionStateKey = "elastic.session.state"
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
  private let lock = NSLock()
  // Persistence and notifications can invoke observers. They never hold the state lock.
  let storageQueue = DispatchQueue(label: "co.elastic.session.storage")
  private var current: Session
  private var lastUpdated: Date
  private var writePending = false
  // Accessed only on storageQueue, including startup before a logger exists.
  private var pendingStarts = [Session]()
  private var eventLogger: OpenTelemetryApi.Logger?

  init(userDefaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
    defaults = userDefaults
    self.now = now
    let saved = userDefaults.dictionary(forKey: Self.sessionStateKey)
    let id = ((saved?["id"] as? String)
      ?? userDefaults.string(forKey: Self.sessionIdKey)).flatMap(UUID.init(uuidString:))?.uuidString
    current = Session(
      id: id ?? UUID().uuidString,
      previousId: saved?["previousId"] as? String)
    lastUpdated = Date(timeIntervalSince1970:
      (saved?["lastUpdated"] as? TimeInterval)
        ?? (userDefaults.object(forKey: Self.sessionTimerKey) as? TimeInterval)
        ?? Date.distantPast.timeIntervalSince1970)
    if id == nil || !isValid() {
      // An absent installation has no predecessor; an expired saved session does.
      let previousId = id
      current = Session(id: UUID().uuidString, previousId: previousId)
      lastUpdated = now()
      scheduleWrite()
      notify(current, at: lastUpdated)
    }
  }

  public func session(_ update: Bool = true) -> String {
    snapshot(update).id
  }

  func snapshot(_ update: Bool = true) -> Session {
    let date = now()
    lock.lock()
    defer { lock.unlock() }
    if update {
      if abs(lastUpdated.timeIntervalSince(date)) >= Self.sessionTimeout {
        rotate(at: date)
      } else {
        lastUpdated = date
        scheduleWrite()
      }
    }
    return current
  }

  public func updateTimeout() {
    let date = now()
    lock.lock()
    lastUpdated = date
    scheduleWrite()
    lock.unlock()
  }

  func refreshSession() {
    let date = now()
    lock.lock()
    rotate(at: date)
    lock.unlock()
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
    scheduleWrite()
    notify(current, at: date)
  }

  private func scheduleWrite() {
    guard !writePending else { return }
    writePending = true
    storageQueue.async { [self] in
      lock.lock()
      let session = current
      let date = lastUpdated
      writePending = false
      lock.unlock()
      var saved: [String: Any] = ["id": session.id, "lastUpdated": date.timeIntervalSince1970]
      saved["previousId"] = session.previousId
      defaults.set(saved, forKey: Self.sessionStateKey)
    }
  }

  func startEvents(logger: OpenTelemetryApi.Logger) {
    storageQueue.async { [self] in
      eventLogger = logger
      let starts = pendingStarts
      pendingStarts.removeAll()
      for session in starts {
        emitStart(session)
      }
    }
  }

  private func emitStart(_ session: Session) {
    guard let eventLogger else {
      pendingStarts.append(session)
      return
    }
    eventLogger.logRecordBuilder()
      .setEventName("session.start")
      .setAttributes(session.attributes)
      .emit()
  }

  private func notify(_ session: Session, at date: Date) {
    storageQueue.async { [self] in
      NotificationCenter.default.post(
        name: .elasticSessionManagerDidRefreshSession, object: self,
        userInfo: ["id": UUID(uuidString: session.id)!, "lastUpdated": date])
      emitStart(session)
    }
  }
}
