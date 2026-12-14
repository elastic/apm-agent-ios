---
navigation_title: "EDOT iOS"
description: Release notes for the Elastic Distribution of OpenTelemetry iOS (previously Elastic APM Agent for iOS).
applies_to:
  stack:
  serverless:
    observability:
products:
  - id: cloud-serverless
  - id: observability
  - id: edot-sdk
mapped_pages:
  - https://www.elastic.co/guide/en/apm/agent/swift/current/release-notes-v1.0.2.html
  - https://www.elastic.co/guide/en/apm/agent/swift/current/release-notes-v1.0.1.html
  - https://www.elastic.co/guide/en/apm/agent/swift/current/release-notes-v1.0.0.html
---

# Elastic Distribution of OpenTelemetry iOS release notes [elastic-apm-ios-agent-release-notes]

Review the changes, fixes, and more in each version of {{edot}} iOS. 

To check for security updates, go to [Security announcements for the Elastic stack](https://discuss.elastic.co/c/announcements/security-announcements/31).

% Release notes includes only features, enhancements, and fixes. Add breaking changes, deprecations, and known issues to the applicable release notes sections. 

% version.next [elastic-apm-ios-agent-versionext-release-notes]
% **Release date:** Month day, year

% ### Features and enhancements [elastic-apm-ios-agent-versionext-features-enhancements]

% ### Fixes [elastic-apm-ios-agent-versionext-fixes]

% next_release_notes
## 2.4.0 [elastic-apm-240-release-notes]
**Release date:** December 14, 2026

* Raise the minimum dependencies to OpenTelemetry-Swift 2.5.2 and OpenTelemetry-Swift Core 2.5.1: [#427](https://github.com/elastic/apm-agent-ios/pull/427)

### Features and enhancements [elastic-apm-ios-agent-240-features-enhancements]

* Add `withExportHeadersInterceptor(_:)` to update OTLP export headers for traces, metrics, and logs without restarting the agent: [#427](https://github.com/elastic/apm-agent-ios/pull/427)
* Add `ElasticApmAgent.flushLogRecords()` to hand pending log records to the exporter: [#432](https://github.com/elastic/apm-agent-ios/pull/432)

### Fixes [elastic-apm-ios-agent-240-fixes]

* Apply configured log filters to crash records reported on the next app launch: [#432](https://github.com/elastic/apm-agent-ios/pull/432)

## 2.3.0 [elastic-apm-230-release-notes]
**Release date:** October 23, 2026

### Features and enhancements [elastic-apm-ios-agent-230-features-enhancements]

* Lower the minimum supported iOS version to 15: [#405](https://github.com/elastic/apm-agent-ios/pull/405)

### Fixes [elastic-apm-ios-agent-230-fixes]

* Fix a data race in clock synchronization during span and log creation by replacing the Kronos dependency with a built-in SNTP client. Apps that imported Kronos through EDOT iOS must now declare it as their own dependency: [#401](https://github.com/elastic/apm-agent-ios/pull/401)
* Export HTTP client spans that have no parent without creating a synthetic parent span: [#406](https://github.com/elastic/apm-agent-ios/pull/406)
* Omit HTTP response status attributes from URLSession spans when a request fails before receiving a response, and set `error.type` to the exception type: [#407](https://github.com/elastic/apm-agent-ios/pull/407)

## 2.2.0 [elastic-apm-220-release-notes]

**Release date:** October 15, 2026

### Features and enhancements [elastic-apm-ios-agent-220-features-enhancements]

* Add `addResourceInterceptor(_:)` to `AgentConfigBuilder` to set resource attributes from code. Values set in code take precedence over `OTEL_RESOURCE_ATTRIBUTES` [#399](https://github.com/elastic/apm-agent-ios/pull/399)

### Fixes [elastic-apm-ios-agent-220-fixes]

* Store a bounded, indexable excerpt of the crash report in `exception.stacktrace` instead of the full report text [#395](https://github.com/elastic/apm-agent-ios/pull/395)

## 2.1.0 [elastic-apm-210-release-notes]

**Release date:** September 11, 2026

### Features and enhancements [elastic-apm-ios-agent-210-features-enhancements]

* Emit `app.installation.id` as a UUID persisted for the lifetime of the install [#388](https://github.com/elastic/apm-agent-ios/pull/388)
* Update default telemetry names to current OpenTelemetry semantic conventions, and add `useLegacyAttributeNames` to restore the previous names [#377](https://github.com/elastic/apm-agent-ios/pull/377)
* Default the OTLP transport to HTTP. gRPC remains available through `useConnectionType(.grpc)` [#372](https://github.com/elastic/apm-agent-ios/pull/372)
* Deprecate the `ElasticAttributes` constants in favor of OpenTelemetry semantic-convention constants [#377](https://github.com/elastic/apm-agent-ios/pull/377)
* Raise the OpenTelemetry-Swift dependency floor to 2.4.1
* Require an explicit OTLP export URL with an `http` or `https` scheme and a host before an enabled agent starts. Do not fall back to a localhost endpoint [#372](https://github.com/elastic/apm-agent-ios/pull/372)

### Fixes [elastic-apm-ios-agent-210-fixes]

* Decode central configuration sample rate from `session_sample_rate` [#391](https://github.com/elastic/apm-agent-ios/pull/391)
* Exclude SDK-owned export and management requests from URLSession tracing [#387](https://github.com/elastic/apm-agent-ios/pull/387)
* Prefer delta aggregation temporality for counters and histograms [#384](https://github.com/elastic/apm-agent-ios/pull/384)
* Isolate persisted traces, metrics, and logs by signal [#376](https://github.com/elastic/apm-agent-ios/pull/376)
* Harden network connection status initialization [#389](https://github.com/elastic/apm-agent-ios/pull/389)

## 2.0.2 [elastic-apm-202-release-notes]

**Release date:** July 28, 2026

### Features and enhancements [elastic-apm-ios-agent-202-features-enhancements]

* Require swift-nio-ssl 2.37.2 or later to ensure builds resolve an up-to-date version [#362](https://github.com/elastic/apm-agent-ios/pull/362)

## 2.0.1 [elastic-apm-201-release-notes]

**Release date:** May 20, 2026

### Features and enhancements [elastic-apm-ios-agent-201-features-enhancements]

* [Breaking] Disable MetricKit instrumentation and make `withAppMetricInstrumentation` a deprecated no-op because it is incompatible with OpenTelemetry-Swift 2.x metrics [#349](https://github.com/elastic/apm-agent-ios/pull/349)

## 2.0.0 [elastic-apm-200-release-notes]

**Release date:** February 24, 2026

### Features and enhancements [elastic-apm-ios-agent-200-features-enhancements]

* [Breaking] Update OpenTelemetry-Swift from 1.17.0 to 2.x and use the new `opentelemetry-swift-core` package for the API and SDK [#321](https://github.com/elastic/apm-agent-ios/pull/321)
* [Breaking] Remove `AgentConfigBuilder.addMetricFilter` and custom metric signal filtering due to upstream metrics API changes [#321](https://github.com/elastic/apm-agent-ios/pull/321)
* Deprecate MetricKit instrumentation because it is incompatible with OpenTelemetry-Swift 2.x metrics [#321](https://github.com/elastic/apm-agent-ios/pull/321)

## 1.4.0 [elastic-apm-140-release-notes]

### Features and enhancements [elastic-apm-ios-agent-140-features-enhancements]

* OpAMP support [#290](https://github.com/elastic/apm-agent-ios/pull/290)

### Fixes [elastic-apm-ios-agent-140-fixes]

* Respect custom exportUrl path [#310](https://github.com/elastic/apm-agent-ios/pull/310)

## 1.3.0 [elastic-apm-130-release-notes]

**Release date:** August 25, 2025

### Features and enhancements [elastic-apm-ios-agent-130-features-enhancements]

* [Breaking] Raise the minimum requirements to Swift 5.10, iOS 16, macOS 13, tvOS 16, and watchOS 10 [#281](https://github.com/elastic/apm-agent-ios/pull/281)
* Updated OpenTelemetry-Swift to version 1.17.0
* Allow signal filters to be mutable [#266](https://github.com/elastic/apm-agent-ios/pull/266)
* Added mutableLogRecord so attributes can be appended during filtering [#271](https://github.com/elastic/apm-agent-ios/pull/271)
* Adds support for custom collector paths [#267](https://github.com/elastic/apm-agent-ios/pull/276)
* Signal interceptors [#283](https://github.com/elastic/apm-agent-ios/pull/283)

## 1.2.1 [elastic-apm-121-release-notes]

**Release date:** February 21, 2025

### Features and enhancements [elastic-apm-ios-agent-121-features-enhancements]

* Updated OpenTelemetry-Swift to version 1.13.0

### Fixes [elastic-apm-ios-agent-121-fixes]

* Make crash reports respect the configured connection type [#249](https://github.com/elastic/apm-agent-ios/pull/249)

## 1.2.0 [elastic-apm-120-release-notes]

### Features and enhancements [elastic-apm-ios-agent-120-features-enhancements]

* Bumped Reachability to version 5.2.4 [#245](https://github.com/elastic/apm-agent-ios/pull/245)
* Updated OpenTelemetry-Swift to version 1.12.1

## 1.1.0 [elastic-apm-110-release-notes]

### Features and enhancements [elastic-apm-ios-agent-110-features-enhancements]

* Updated OpenTelemetry-Swift to version 1.11.0

## 1.0.5 [elastic-apm-105-release-notes]

### Fixes [elastic-apm-ios-agent-105-fixes]

* Fixes HTTP connection type [#239](https://github.com/elastic/apm-agent-ios/pull/239)

## 1.0.4 [elastic-apm-104-release-notes]

### Fixes [elastic-apm-ios-agent-104-fixes]

* Updated privacy manifest [#233](https://github.com/elastic/apm-agent-ios/pull/233)

## 1.0.3 [elastic-apm-103-release-notes]

### Features and enhancements [elastic-apm-ios-agent-103-features-enhancements]

* Added options to use HTTP instead of GRPC for Exporters [#228](https://github.com/elastic/apm-agent-ios/pull/228)

### Fixes [elastic-apm-ios-agent-103-fixes]

* Fixed ntp clock logging to only occur once. [#229](https://github.com/elastic/apm-agent-ios/pull/229)

## 1.0.2 [elastic-apm-ios-agent-102-release-notes]

### Features and enhancements [elastic-apm-ios-agent-102-features-enhancements]

* Added Privacy Manifest file [#217](https://github.com/elastic/apm-agent-ios/pull/217).

## 1.0.1 [elastic-apm-ios-agent-101-release-notes]

### Fixes [elastic-apm-ios-agent-101-fixes]

* Fixed memory leaks related to NTP usage [#212](https://github.com/elastic/apm-agent-ios/pull/212).

## 1.0.0 [elastic-apm-ios-agent-100-release-notes]

### Features and enhancements [elastic-apm-ios-agent-100-features-enhancements]

* Added network status to all signals [#202](https://github.com/elastic/apm-agent-ios/pull/202).
* Added session.id to crash reports [#197](https://github.com/elastic/apm-agent-ios/pull/197).
