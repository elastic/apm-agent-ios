---
navigation_title: Configuration
description: Comprehensive list of configuration parameters for the Elastic Distribution of OpenTelemetry iOS (EDOT iOS).
applies_to:
  stack:
  serverless:
    observability:
  product:
    edot_ios: ga
products:
  - id: cloud-serverless
  - id: observability
  - id: edot-sdk
mapped_pages:
  - https://www.elastic.co/guide/en/apm/agent/swift/current/configuration.html
---

# Configure the EDOT iOS SDK [configuration]

This page contains the configuration available for EDOT iOS, including values you set during initialization and values you can update remotely afterward.

Just getting started? Complete [Agent setup](getting-started.md#initialize) first.

## Initialization configuration [initialization-configuration]

Create an `AgentConfiguration` with `AgentConfigBuilder` and pass it to `ElasticApmAgent.start`:

```swift
import ElasticApm
import Foundation

let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withApiKey("your-api-key")
  .build()

ElasticApmAgent.start(with: configuration)
```

### Export connectivity [export-connectivity]

Configure where EDOT iOS exports telemetry and which OTLP transport it uses:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://collector.example.com:4318")!) // <1>
  .build()
```

1. The base endpoint that receives OTLP data.

#### `withExportUrl(_:)` [withExportUrl]

| Type | Required |
| --- | --- |
| `URL` | Yes |

Sets the required OTLP endpoint provided by an Elastic Agent OTLP endpoint or the Elastic Cloud Managed OTLP Endpoint.
An enabled agent does not start without a valid `http` or `https` URL with a host.

When the connection type is `.http`, EDOT iOS appends `/v1/traces`, `/v1/metrics`, or `/v1/logs` to the configured path for each signal. When the connection type is `.grpc`, all signals use the configured gRPC endpoint.

#### `useConnectionType(_:)` [useConnectionType]

| Type | Default |
| --- | --- |
| `AgentConnectionType` | `.http` |

Selects the OTLP transport:

- `.grpc` uses the OTLP/gRPC exporters.
- `.http` uses the OTLP/HTTP exporters.

OTLP/HTTP is the default. Use `.useConnectionType(.grpc)` only when the OTLP
endpoint requires gRPC. The export URL controls security: `https` enables TLS
and `http` uses plaintext. Make sure the endpoint supports the selected
transport. An Elastic OTLP endpoint commonly listens on port `4317` for
gRPC and `4318` for HTTP.

#### `withExportHeadersInterceptor(_:)` [withExportHeadersInterceptor]

```{applies_to}
product:
  edot_ios: ga 2.4.0
```

| Type | Default |
| --- | --- |
| `Interceptor<[String: String]>` | Not set |

Adds, changes, or removes the headers EDOT iOS sends when it exports traces,
metrics, and logs. Use it to apply credentials that change while the app runs,
such as a rotated token, without restarting the agent. The interceptor receives
the headers EDOT iOS is about to send, including the `Authorization` header from
`withApiKey(_:)` or `withSecretToken(_:)`, and returns the final set of headers:

```swift
import ElasticApm
import Foundation

let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withApiKey("your-api-key")
  .withExportHeadersInterceptor(ClosureInterceptor<[String: String]> { headers in
    var updatedHeaders = headers
    updatedHeaders["x-project-id"] = "your-project-id"
    return updatedHeaders
  })
  .build()
```

EDOT iOS calls the interceptor before each export, sometimes from several
threads at once, so keep it fast and thread-safe.

#### `withServerUrl(_:)` [withServerUrl]

```{applies_to}
product:
  edot_ios: deprecated 2.0.0
```

| Type | Default |
| --- | --- |
| `URL` | Not set |

Sets a single URL host endpoint that handles both OTLP data export and central configuration.
This option is deprecated: do not use it for new integrations. Use
[`withExportUrl(_:)`](#withExportUrl) for OTLP data export and
[`withManagementUrl(_:)`](#withManagementUrl) for central configuration instead.
It remains temporarily source compatible; when both URL methods are called,
`withExportUrl(_:)` takes precedence.

#### Deprecated split endpoint properties [deprecated-split-endpoint-properties]

`AgentConfiguration.collectorHost`, `collectorPath`, `collectorPort`, and
`collectorTLS` are deprecated compatibility properties. Do not use them for new
integrations. Configure the full endpoint with
[`withExportUrl(_:)`](#withExportUrl) and start with
`ElasticApmAgent.start(with:)` instead.

Existing integrations can temporarily mutate one or more of these properties
after `build()`. When no full export URL is supplied, EDOT iOS synthesizes an
HTTP(S) endpoint from their live values and logs a migration warning. When a
full export URL is supplied, it remains authoritative, the mutations are
ignored, and EDOT iOS logs an ignored-mutation warning.

### Authentication [authentication]

EDOT iOS supports APM agent keys and secret tokens. Configure only one authentication method. If you call both methods, the last value set on the builder is used.

#### `withApiKey(_:)` [withApiKey]

| Type | Default |
| --- | --- |
| `String` | No authentication |

Sets an APM agent key and sends it in the `Authorization` header using the `ApiKey` scheme:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withApiKey("your-api-key")
  .build()
```

Create an [APM agent key for EDOT SDKs](docs-content://solutions/observability/apm/opentelemetry/create-apm-agent-key-for-edot-sdks.md) to use least-privilege credentials.

#### `withSecretToken(_:)` [secretToken]

| Type | Default |
| --- | --- |
| `String` | No authentication |

Sets an APM secret token and sends it in the `Authorization` header using the `Bearer` scheme:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withSecretToken("your-secret-token")
  .build()
```

Refer to [APM secret tokens](docs-content://solutions/observability/apm/secret-token.md) for deployment requirements.

### Remote management connectivity [remote-management-connectivity]

EDOT iOS retrieves central configuration from a central configuration (OpAMP) endpoint.

#### `withManagementUrl(_:)` [withManagementUrl]

| Type | Default |
| --- | --- |
| `URL` | Not set |

Sets the OpAMP endpoint used for central configuration. Set it explicitly and enable OpAMP:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withManagementUrl(
    URL(string: "https://your-opamp-endpoint:4320/v1/opamp")!
  )
  .useOpAMP()
  .build()
```

#### `useOpAMP()` [useOpAMP]

| Type | Default |
| --- | --- |
| Method call | Disabled |

Enables OpAMP-based central configuration. When enabled, EDOT iOS treats `withManagementUrl(_:)` as an OpAMP endpoint.

Refer to [Central configuration](#central-configuration) for the complete setup.

#### `withRemoteManagement(_:)` [withRemoteManagement]

| Type | Default |
| --- | --- |
| `Bool` | {applies_to}`edot_ios: ga 2.3.0+` `false`<br><br>{applies_to}`edot_ios: ga 1.3-2.2` `true` |

Set to `true` to start the legacy central configuration poll when OpAMP is not enabled. This setting does not affect central configuration selected with `useOpAMP()`.

### Telemetry attribute compatibility [telemetry-attribute-compatibility]

```yaml {applies_to}
product:
  edot_ios: ga 2.1.0+
```

EDOT iOS emits current OpenTelemetry semantic-convention names by default.

#### `useLegacyAttributeNames(_:)` [useLegacyAttributeNames]

| Type | Default |
| --- | --- |
| `Bool` | `false` |

Restores the telemetry names emitted before the semantic-convention cleanup.
Use this temporary compatibility option only until dashboards, alerts, or other
consumers migrate to the current names:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .useLegacyAttributeNames(true)
  .build()
```

When enabled, this option restores the following legacy output:

- URLSession spans use the old HTTP attributes such as `http.method`,
  `http.url`, and `http.status_code` instead of stable HTTP attributes.
- Application lifecycle events use `lifecycle` and `lifecycle.state` instead
  of `device.app.lifecycle` and `ios.app.state`.
- CPU and memory gauges use `system.cpu.usage` and `system.memory.usage` with
  `state` set to `app`. CPU values use the previous percent-sum scale instead
  of the `process.cpu.utilization` ratio.
- Crash log records use the `crash` event name instead of `app.crash`.
- Build identity uses `service.build` instead of `app.build_id`.
- {applies_to}`edot_ios: ga 2.5.0` `telemetry.sdk.name` is `iOS` instead of
  `opentelemetry`, and `telemetry.sdk.version` is `semver:` followed by the
  EDOT iOS version instead of the OpenTelemetry Swift SDK version.

The option changes only these compatibility names and the CPU value coupled to
its metric name. It does not turn off other fixes or instrumentation.

#### `ElasticAttributes` constants [deprecated-elastic-attributes]

```yaml {applies_to}
product:
  edot_ios: deprecated 2.1.0+
```

`ElasticAttributes` and all of its cases are deprecated in source in EDOT iOS
2.1.0. New integrations must use the upstream OpenTelemetry semantic
convention constants:

- Replace `ElasticAttributes.deviceIdentifier` with
  `SemanticConventions.Device.id`.
- Replace `ElasticAttributes.sessionId` with
  `SemanticConventions.Session.id`.
- Replace `ElasticAttributes.serviceBuild` with
  `SemanticConventions.App.buildId`.
- `ElasticAttributes.exportTimestamp` has no semantic-convention attribute
  replacement. Use the timestamps carried by OpenTelemetry signals.

The deprecated `enum` remains available for source compatibility.

### Session behavior [session-behavior]

EDOT iOS makes a span sampling decision when a new app session begins.

#### `withSessionSampleRate(_:)` [withSessionSampleRate]

| Type | Default | Range |
| --- | --- | --- |
| `Double` | `1.0` | `0.0` through `1.0` |

Sets the probability that spans from a new session are sampled. A value of `1.0` samples every session, `0.0` samples none. Values outside this range are clamped to the closest valid value.

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withSessionSampleRate(0.5)
  .build()
```

The sampling decision is reused for the session so related spans are kept together. A session expires after 30 minutes of inactivity.

{applies_to}`edot_ios: ga 2.5.0` A session also expires 4 hours after it starts, even while the app stays in use.

### Flush log records [flush-log-records]

```{applies_to}
product:
  edot_ios: ga 2.4.0
```

Call `ElasticApmAgent.flushLogRecords()` to hand pending log records to the exporter before the next scheduled batch:

```swift
ElasticApmAgent.flushLogRecords()
```

The call hands pending records to the exporter and waits for an export already in progress, so call it where blocking is acceptable. Before the agent starts, the call returns immediately. After the handoff, the exporter sends the records to the endpoint.

### Filter signals [filter-signals]

Filters run before spans or log records are exported. Return `true` to keep a signal or `false` to drop it.

#### `addSpanFilter(_:)` [addSpanFilter]

Adds a span filter:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .addSpanFilter { span in
    span.name != "health-check"
  }
  .build()
```

You can add multiple filters. A span is dropped when any filter returns `false`.

#### `addLogFilter(_:)` [addLogFilter]

Adds a log record filter:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .addLogFilter { logRecord in
    logRecord.severity != .trace
  }
  .build()
```

You can add multiple filters. A log record is dropped when any filter returns `false`.

{applies_to}`edot_ios: ga 2.4.0` Log filters also apply to crash records sent after the app restarts. A rejected crash record is discarded and its stored report is purged.

### Intercept attributes [intercept-attributes]

Attribute interceptors run on every span or log record and can read, add, replace, or remove attributes.

#### `addSpanAttributeInterceptor(_:)` [addSpanAttributeInterceptor]

Adds an interceptor for span attributes:

```swift
import ElasticApm
import OpenTelemetryApi

let interceptor = ClosureInterceptor<[String: AttributeValue]> { attributes in
  var updatedAttributes = attributes
  updatedAttributes["myapp.release_channel"] = .string("beta")
  return updatedAttributes
}

let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .addSpanAttributeInterceptor(interceptor)
  .build()
```

#### `addLogRecordAttributeInterceptor(_:)` [addLogRecordAttributeInterceptor]

Adds an interceptor for log record attributes:

```swift
import ElasticApm
import OpenTelemetryApi

let interceptor = ClosureInterceptor<[String: AttributeValue]> { attributes in
  var updatedAttributes = attributes
  updatedAttributes["myapp.release_channel"] = .string("beta")
  return updatedAttributes
}

let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .addLogRecordAttributeInterceptor(interceptor)
  .build()
```

You can add multiple interceptors. EDOT iOS runs them in the order they were added.

#### `addResourceInterceptor(_:)` [addResourceInterceptor]

```{applies_to}
product:
  edot_ios: ga 2.2.0
```

| Type | Default |
| --- | --- |
| `some Interceptor<Resource>` | Not set |

Adds an interceptor for the resource. When EDOT iOS starts, resource interceptors receive the detected resource attributes merged with `OTEL_RESOURCE_ATTRIBUTES`. Their output is the resource on every exported span, log record, and metric.

```swift
import ElasticApm
import OpenTelemetryApi
import OpenTelemetrySdk

let interceptor = ClosureInterceptor<Resource> { resource in
  resource.merging(other: Resource(attributes: [
    "myapp.release_channel": .string("beta")
  ]))
}

let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .addResourceInterceptor(interceptor)
  .build()
```

If you add more than one resource interceptor, each one receives the output of the interceptor added before it.

Resource attribute keys must be non-empty, at most 255 characters long, and printable ASCII. When any key breaks these rules, `Resource(attributes:)` keeps none of the attributes passed to it. If the resource returned by an interceptor has no attributes, EDOT iOS ignores that interceptor's output, passes the resource it received on to the next interceptor, and logs an error.

### Disable the SDK [disable-sdk]

#### `disableAgent()` [disableAgent]

Builds a configuration that prevents EDOT iOS from starting:

```swift
let configuration = AgentConfigBuilder()
  .disableAgent()
  .build()

ElasticApmAgent.start(with: configuration)
```

Use this when you need to keep the dependency in your app but disable it for a
build or environment. Intentionally disabled configurations do not require an
export URL because they do not initialize telemetry.

## Automatic instrumentation configuration [instrumentationConfiguration]

Create an `InstrumentationConfiguration` with `InstrumentationConfigBuilder` and pass it as the second argument to `ElasticApmAgent.start`:

```swift
let agentConfiguration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .build()

let instrumentationConfiguration = InstrumentationConfigBuilder()
  .withCrashReporting(false)
  .withSystemMetrics(false)
  .build()

ElasticApmAgent.start(
  with: agentConfiguration,
  instrumentationConfiguration
)
```

### Instrumentation options [instrumentationConfigOptions]

#### `withCrashReporting(_:)` [withCrashReporting]

| Type | Default |
| --- | --- |
| `Bool` | `true` |

Turns [crash reporting](automatic-instrumentation.md#crash-reporting) on or off.

#### `withURLSessionInstrumentation(_:)` [withURLSessionInstrumentation]

| Type | Default |
| --- | --- |
| `Bool` | `true` |

Turns [URLSession instrumentation](automatic-instrumentation.md#urlsession-instrumentation) on or off.

#### `withScreenTrackingStrategy(_:)` [withScreenTrackingStrategy]

```{applies_to}
product:
  edot_ios: ga 2.4.0
```

| Type | Default |
| --- | --- |
| `ScreenTrackingStrategy?` | `ViewControllerScreenTrackingStrategy()` on iOS, `nil` on other platforms |

Sets how EDOT iOS detects [screens](#screen-tracking). Pass `nil` to turn off automatic detection. The [screen recorder](#report-screens-from-your-application) keeps working.

#### `withAppMetricInstrumentation(_:)` [withAppMetricInstrumentation]

```{applies_to}
product:
  edot_ios: deprecated 2.0.1
```

| Type | Default |
| --- | --- |
| `Bool` | `true` |

Previously turned [MetricKit](https://developer.apple.com/documentation/metrickit) instrumentation on or off. This option is deprecated and has no effect because MetricKit instrumentation is incompatible with OpenTelemetry-Swift 2.x metrics.

#### `withSystemMetrics(_:)` [withSystemMetrics]

| Type | Default |
| --- | --- |
| `Bool` | `true` |

Turns [CPU and memory metrics](automatic-instrumentation.md#system-metrics) on or off.

#### `withLifecycleEvents(_:)` [withLifecycleEvents]

| Type | Default |
| --- | --- |
| `Bool` | `true` |

Turns [application lifecycle events](automatic-instrumentation.md#app-lifecycle-events) on or off.

#### `withPersistentStorageConfiguration(_:)` [withPersistentStorageConfiguration]

| Type | Default |
| --- | --- |
| `PersistencePerformancePreset` | `.default`, equivalent to `.lowRuntimeImpact` |

Configures [persistent storage](https://github.com/open-telemetry/opentelemetry-swift/tree/main/Sources/Exporters/Persistence) for traces, metrics, and logs:

```swift
let instrumentationConfiguration = InstrumentationConfigBuilder()
  .withPersistentStorageConfiguration(.instantDataDelivery)
  .build()
```

The available upstream presets are:

- `.lowRuntimeImpact`, the default, which favors lower runtime overhead.
- `.instantDataDelivery`, which checks for exportable data more often.

### Screen tracking [screen-tracking]

```{applies_to}
product:
  edot_ios: ga 2.4.0
```

EDOT iOS adds the current screen name as the `app.screen.name` attribute to spans and log records. A span keeps the screen name from when it started. A log record uses the name that is current when it's emitted. For example, work queued on one screen can start on another and carry the second screen's name. Background work can carry the last screen name. A [crash record](automatic-instrumentation.md#crash-reporting) carries the screen that was current when the app crashed.

On iOS, EDOT iOS tracks view controllers whose views load after the agent starts. Each tracked view controller is a screen named after its class, for example `CartViewController`. EDOT iOS treats these view controllers as parts of other screens rather than as screens:

- Navigation, tab bar, split view, and page view controllers.
- View controllers embedded as children of another view controller that is none of those containers.
- View controllers that Apple frameworks provide, such as alerts and SwiftUI hosting controllers.

When a tracked view controller's view loads, EDOT iOS starts an `elastic.app.screen.load` span that ends when the view controller first appears, so the load includes the transition animation. The duration measures load time, not time spent on the screen. An open load also ends when another load starts or when its view controller is deallocated before appearing. Each time a screen appears, its name becomes current again without a new load. When a presented view controller such as a sheet is dismissed, the screen it covered becomes current again.

While a load is open, spans started without an explicit parent or an active span become children of the load, such as the URLSession requests that fetch the screen's data. To start a new trace during a load, call `setNoParent()` on the span builder.

EDOT iOS decides whether a view controller is a screen when its view loads. Add a child view controller to its parent with `addChild(_:)` before you access the child's view, so EDOT iOS treats it as part of the parent's screen.

On tvOS, macOS, and watchOS, or for screens shown before the agent starts, report screens with the [screen recorder](#report-screens-from-your-application).

#### Rename or exclude view controllers [rename-or-exclude-view-controllers]

Pass a resolver to `ViewControllerScreenTrackingStrategy`. EDOT iOS calls it on the main thread once for each view controller whose view loads. Return a name to track the view controller as a screen, or `nil` to exclude it. Call `defaultResolver(_:)` to keep the default rules for the other view controllers:

```swift
import ElasticApm
import UIKit

let instrumentationConfiguration = InstrumentationConfigBuilder()
  .withScreenTrackingStrategy(
    ViewControllerScreenTrackingStrategy { viewController in
      switch viewController {
      case is HomeViewController:
        return "Home"
      case is SideMenuViewController:
        return nil
      default:
        return ViewControllerScreenTrackingStrategy.defaultResolver(viewController)
      }
    }
  )
  .build()
```

Use names that stay the same across languages and content, such as `OrderDetail` instead of a translated title or `Order #1234`, so each screen appears under one name.

#### Report screens from your application [report-screens-from-your-application]

You can call the running agent's `screenRecorder` from any thread. In SwiftUI, use `.onAppear` to set the current screen when a view appears:

```swift
.onAppear {
  ElasticApmAgent.shared()?.screenRecorder.setCurrentScreen("Cart")
}
```

To measure load time, call `startScreenLoad(_:)` when loading begins. This also sets the current screen. Call `end()` when the screen appears so unrelated spans don't become children of the load. Later `end()` calls have no effect.

```swift
let load = ElasticApmAgent.shared()?.screenRecorder.startScreenLoad("Checkout")

// When the Checkout screen has appeared:
load?.end()
```

The current screen is a single process-wide name, and the most recent call from EDOT iOS or your application sets it. When a tracked view controller appears, its name replaces a name you set. If your own view controllers host SwiftUI screens, exclude them with the [resolver](#rename-or-exclude-view-controllers). To report every screen yourself, turn off view controller detection:

```swift
import ElasticApm

let instrumentationConfiguration = InstrumentationConfigBuilder()
  .withScreenTrackingStrategy(nil)
  .build()
```

#### Replace view controller detection [replace-view-controller-detection]

To replace view controller detection with your own, implement `ScreenTrackingStrategy` and pass it to `withScreenTrackingStrategy(_:)`. EDOT iOS calls `start(recorder:)` once, on the thread that starts the agent. Keep the recorder to report screens for the rest of the app's lifetime. The following strategy reports the screens of an application-defined `AppRouter`:

```swift
import ElasticApm

final class RouterScreenTracking: ScreenTrackingStrategy {
  private let router: AppRouter

  init(router: AppRouter) {
    self.router = router
  }

  func start(recorder: ScreenRecorder) {
    router.onRouteChange { route in
      recorder.setCurrentScreen(route.name)
    }
  }
}
```

## Resource attributes [resourceAttributeInjection]

EDOT iOS detects app, device, operating system, process, and telemetry SDK resource attributes. It also reads custom resource attributes from `OTEL_RESOURCE_ATTRIBUTES`.

{applies_to}`edot_ios: ga 2.5.0` The resource identifies EDOT iOS with `telemetry.distro.name` set to `elastic` and `telemetry.distro.version` set to the EDOT iOS version. The `telemetry.sdk.name`, `telemetry.sdk.language`, and `telemetry.sdk.version` attributes describe the OpenTelemetry Swift SDK that EDOT iOS is built on.

{applies_to}`edot_ios: ga 2.1.0` By default, the resource includes
`app.installation.id`, a random UUID created the first time the app opens and
persisted in `UserDefaults` for the lifetime of the installation. The default
value resets when the app is uninstalled and is never derived from a device
identifier.

To override this identifier or provide other custom resource attributes, set
`OTEL_RESOURCE_ATTRIBUTES` in the process environment or your app's
`Info.plist`:

```xml
<key>OTEL_RESOURCE_ATTRIBUTES</key>
<string>deployment.environment.name=staging,service.name=my-ios-app</string>
```

The format is a comma-separated list of `key=value` pairs. Values from the process environment override matching values from `Info.plist`.

{applies_to}`edot_ios: ga 2.2.0` To set resource attributes in code, use [`addResourceInterceptor(_:)`](#addResourceInterceptor). Values set in code take precedence over `OTEL_RESOURCE_ATTRIBUTES` from both the process environment and `Info.plist`.

Resource attributes affect how {{kib}} identifies and groups telemetry. Take care when overriding attributes such as `service.name`, `service.version`, and `deployment.environment.name`.

### Deployment environment [deployment-environment]

EDOT iOS sets `deployment.environment.name` to `default`. Override it with `OTEL_RESOURCE_ATTRIBUTES`:

```text
deployment.environment.name=staging
```

## Dynamic configuration [dynamic-configuration]

Dynamic settings can change after EDOT iOS starts. The SDK retrieves them through [Central configuration](#central-configuration).

### Recording [recording]

Controls whether EDOT iOS processes and exports log records. Central configuration polling remains active when recording is disabled.

| Default | Type | Dynamic |
| --- | --- | --- |
| `true` | Boolean | Yes |

### Session sample rate [session-sample-rate]

Controls the probability that spans from a new session are sampled. The value can range from `0.0` to `1.0`.

The setting is evaluated when a new session begins. This keeps related spans together instead of making a separate decision for every span.

| Default | Type | Dynamic |
| --- | --- | --- |
| `1.0` | Double | Yes |

## Central configuration [central-configuration]

```{applies_to}
product:
  edot_ios: preview 1.4.0
```

EDOT iOS receives central configuration from a central configuration (OpAMP) endpoint.

To use an OpAMP endpoint:

```swift
let configuration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .withManagementUrl(
    URL(string: "https://your-opamp-endpoint:4320/v1/opamp")!
  )
  .withApiKey("your-api-key")
  .useOpAMP()
  .build()

ElasticApmAgent.start(with: configuration)
```

Refer to [Central configuration for EDOT SDKs](opentelemetry://reference/central-configuration.md) for Elastic Agent and {{kib}} setup.

### Available settings [central-configuration-settings]

{applies_to}`edot_ios: ga 2.1.0` The OpAMP `elastic` config map uses these keys.

| Setting | Key | Description | Type |
| --- | --- | --- | --- |
| Recording | `recording` | Whether EDOT iOS processes and exports log records. | Dynamic |
| Session sample rate | `session_sample_rate` | The probability that spans from a new session are sampled. | Dynamic |
