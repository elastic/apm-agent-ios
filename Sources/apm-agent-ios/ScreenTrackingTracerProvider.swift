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

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

// Parent selection belongs at the builder boundary, before sampling and processor callbacks.
// The span/log processors still own screen attributes; UIKit owns screen detection.
final class ScreenTrackingTracerProvider: TracerProvider {
  let delegate: TracerProviderSdk

  init(_ delegate: TracerProviderSdk) {
    self.delegate = delegate
  }

  func get(
    instrumentationName: String,
    instrumentationVersion: String?,
    schemaUrl: String?,
    attributes: [String: AttributeValue]?
  ) -> Tracer {
    ScreenTrackingTracer(delegate.get(
      instrumentationName: instrumentationName,
      instrumentationVersion: instrumentationVersion,
      schemaUrl: schemaUrl,
      attributes: attributes))
  }
}

private final class ScreenTrackingTracer: Tracer {
  let delegate: Tracer
  init(_ delegate: Tracer) { self.delegate = delegate }

  func spanBuilder(spanName: String) -> SpanBuilder {
    ScreenTrackingSpanBuilder(delegate.spanBuilder(spanName: spanName))
  }
}

private final class ScreenTrackingSpanBuilder: SpanBuilder {
  private let delegate: SpanBuilder
  private var hasExplicitParent = false

  init(_ delegate: SpanBuilder) { self.delegate = delegate }

  @discardableResult func setParent(_ parent: Span) -> Self {
    hasExplicitParent = true
    delegate.setParent(parent)
    return self
  }

  @discardableResult func setParent(_ parent: SpanContext) -> Self {
    hasExplicitParent = true
    delegate.setParent(parent)
    return self
  }

  @discardableResult func setNoParent() -> Self {
    hasExplicitParent = true
    delegate.setNoParent()
    return self
  }

  @discardableResult func setActive(_ active: Bool) -> Self {
    delegate.setActive(active)
    return self
  }

  @discardableResult func addLink(spanContext: SpanContext) -> Self {
    delegate.addLink(spanContext: spanContext)
    return self
  }

  @discardableResult func addLink(
    spanContext: SpanContext, attributes: [String: AttributeValue]
  ) -> Self {
    delegate.addLink(spanContext: spanContext, attributes: attributes)
    return self
  }

  @discardableResult func setAttribute(key: String, value: AttributeValue) -> Self {
    delegate.setAttribute(key: key, value: value)
    return self
  }

  @discardableResult func setSpanKind(spanKind: SpanKind) -> Self {
    delegate.setSpanKind(spanKind: spanKind)
    return self
  }

  @discardableResult func setStartTime(time: Date) -> Self {
    delegate.setStartTime(time: time)
    return self
  }

  private func prepareParent() {
    guard !hasExplicitParent else { return }
    if let active = OpenTelemetry.instance.contextProvider.activeSpan {
      delegate.setParent(active)
    } else if let load = DefaultScreenRecorder.shared.loadContext {
      delegate.setParent(load)
    } else {
      delegate.setNoParent()
    }
  }

  func startSpan() -> Span {
    prepareParent()
    return delegate.startSpan()
  }

  func withActiveSpan<T>(_ operation: (any SpanBase) throws -> T) rethrows -> T {
    prepareParent()
    return try delegate.withActiveSpan(operation)
  }

  func withActiveSpan<T>(_ operation: (any SpanBase) async throws -> T) async rethrows -> T {
    prepareParent()
    return try await delegate.withActiveSpan(operation)
  }
}
