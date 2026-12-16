---
navigation_title: Automatic instrumentation
description: Instrument iOS applications automatically using EDOT iOS.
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
  - https://www.elastic.co/guide/en/apm/agent/swift/current/Instrumentation.html
  - https://www.elastic.co/guide/en/apm/agent/swift/current/supported-technologies.html
---

# Automatic instrumentation for iOS applications with EDOT iOS [Instrumentation]

EDOT iOS can automatically generate telemetry on your behalf. This allows you to capture telemetry for supported Apple APIs and app lifecycle events without writing [manual instrumentation](manual-instrumentation.md).

## Installation [supported-instrumentations-installation]

Automatic instrumentations are bundled with EDOT iOS. After you add and [initialize the SDK](getting-started.md#initialize), supported instrumentations are enabled by default.

You do not need to add separate instrumentation packages.

## Configuration [automatic-instrumentation-configuration]

Use `InstrumentationConfigBuilder` to turn individual instrumentations on or off:

```swift
import ElasticApm
import Foundation

let agentConfiguration = AgentConfigBuilder()
  .withExportUrl(URL(string: "https://your-otlp-endpoint")!)
  .build()

let instrumentationConfiguration = InstrumentationConfigBuilder()
  .withCrashReporting(true)
  .withURLSessionInstrumentation(true)
  .withSystemMetrics(true)
  .withLifecycleEvents(true)
  .build()

ElasticApmAgent.start(
  with: agentConfiguration,
  instrumentationConfiguration
)
```

Refer to [Automatic instrumentation configuration](configuration.md#instrumentationconfiguration) for all options and defaults.

## Supported instrumentations [supported-instrumentations]

### URLSession instrumentation [urlsession-instrumentation]

URLSession instrumentation creates spans for requests made with `URLSession` and injects W3C trace context headers into outgoing requests. These headers connect the mobile span with spans created by an instrumented backend.

By default, EDOT iOS names spans using the HTTP method and destination host, for example `GET api.example.com`.

When a response has a status code from `400` through `599`, EDOT iOS adds an exception event with the status code and its localized description. Transport errors are also recorded as exception events.

{applies_to}`edot_ios: ga 2.3.0` When a request ends before receiving an HTTP response, its span omits `http.response.status_code` and sets `error.type` to the exception type.

URLSession spans include the current network connection type when it is available.

URLSession instrumentation is provided by OpenTelemetry-Swift. Refer to the [URLSession instrumentation source](https://github.com/open-telemetry/opentelemetry-swift/tree/main/Sources/Instrumentation/URLSession) for upstream implementation details.

### Screen tracking [screen-tracking]

```{applies_to}
product:
  edot_ios: ga 2.4.0
```

EDOT iOS adds the current screen name as the `app.screen.name` attribute to spans and log records. A span keeps the screen name from when it started. A log record uses the name that is current when it's emitted. For example, work queued on one screen can start on another and carry the second screen's name. Background work can carry the last screen name. A [crash record](#crash-reporting) carries the screen that was current when the app crashed.

On iOS, EDOT iOS tracks view controllers whose views load after the agent starts. Each tracked view controller is a screen named after its class, for example `CartViewController`. EDOT iOS treats these view controllers as parts of other screens rather than as screens:

- Navigation, tab bar, split view, and page view controllers.
- View controllers embedded as children of another view controller that is none of those containers.
- View controllers that Apple frameworks provide, such as alerts and SwiftUI hosting controllers.

When a tracked view controller's view loads, EDOT iOS starts an `elastic.app.screen.load` span that ends when the view controller first appears, so the load includes the transition animation. The duration measures load time, not time spent on the screen. An open load also ends when another load starts. Each time a screen appears, its name becomes current again without a new load.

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

Use the running agent's `screenRecorder` to report screens from your own code, such as SwiftUI views. You can call it from any thread:

- `setCurrentScreen(_:)` makes a name the current screen.
- `startScreenLoad(_:)` makes a name current and starts a load. Call `end()` on the returned handle when the screen has appeared, so later unrelated spans don't become children of the load. Later `end()` calls have no effect.

```swift
import ElasticApm

let recorder = ElasticApmAgent.shared()?.screenRecorder
recorder?.setCurrentScreen("Cart")

let load = recorder?.startScreenLoad("Checkout")
// When the Checkout screen has appeared:
load?.end()
```

For SwiftUI, set the current screen when a view appears:

```swift
import ElasticApm
import SwiftUI

struct CartView: View {
  var body: some View {
    List {
      Text("Elastic mug")
    }
    .onAppear {
      ElasticApmAgent.shared()?.screenRecorder.setCurrentScreen("Cart")
    }
  }
}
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

### Crash reporting [crash-reporting]

EDOT iOS captures app crashes and reports them using the OpenTelemetry [Events API](https://opentelemetry.io/docs/specs/otel/logs/event-api/).

A crash is stored on the device when it occurs. The SDK loads and exports the report on the next app launch as a log event with:

- Event name `app.crash`.
- Fatal severity.
- Exception type and message containing the signal name, code, and address.
- {applies_to}`edot_ios: ga 2.2.0` Stack trace containing an excerpt of the PLCrashReporter iOS text report.
- The session ID from the crashed app session.
- The last known network connection type on supported iOS devices.
- {applies_to}`edot_ios: ga 2.4.0` The [screen](#screen-tracking) that was current when the app crashed.

Crash reporting is enabled by default.

These events can be viewed from {{kib}}'s iOS dashboard in the **Crashes** section. Refer to
[Visualize telemetry](getting-started.md#visualize-telemetry) for instructions to install and
open the dashboard.

#### Test crash reporting [test-crash-reporting]

Crash capture is turned off while a debugger is attached. A crash triggered during a normal Xcode debug session is not recorded.

To test crash reporting:

1. In Xcode, select **Product** → **Scheme** → **Edit Scheme**.
2. Select **Run**, then open the **Info** tab.
3. Clear **Debug executable**.
4. Build and run the app.
5. Trigger the crash.
6. Launch the app again to send the pending crash report.

Alternatively, install the app, stop the Xcode session, and launch it from the device home screen before triggering the crash.

:::{note}
Crash reports are sent on the next app launch, not at the time of the crash.
:::

### System metrics [system-metrics]

```{applies_to}
product:
  edot_ios: ga 2.1.0
```

EDOT iOS records app CPU and memory usage:

| Metric | Description | Instrument | Unit | Attributes |
| --- | --- | --- | --- | --- |
| `process.cpu.utilization` | Sum of the app's per-thread CPU percentages divided by 100 and by the active processor count, clamped to 0–1 | Observable gauge | `1` | `cpu.mode=total` |
| `process.memory.usage` | Physical memory footprint of the app process | Observable up-down counter | `By` | None |

To restore the legacy metric names and output, see [`useLegacyAttributeNames(_:)`](configuration.md#useLegacyAttributeNames).

### Application lifecycle events [app-lifecycle-events]

```{applies_to}
product:
  edot_ios: ga 2.1.0
```

EDOT iOS creates `device.app.lifecycle` log events when the app changes state.

The `ios.app.state` attribute can have the following values:

| Value | App transition |
| --- | --- |
| `active` | The app became active. |
| `inactive` | The app is about to become inactive. |
| `background` | The app entered the background. |
| `foreground` | The app is about to enter the foreground. |
| `terminate` | The app is about to terminate. |

To restore the legacy event name and attribute, see [`useLegacyAttributeNames(_:)`](configuration.md#useLegacyAttributeNames).

## Understanding automatic-instrumentation scope [automatic-instrumentation-scope]

Automatic instrumentation captures telemetry only for the APIs and lifecycle events listed on this page. It cannot instrument:

- Custom or proprietary frameworks.
- Closed-source components without instrumentation support.
- Application-specific business logic.

If your app uses code that is not covered by automatic instrumentation, use one of the following approaches:

1. **Native OpenTelemetry support** — Some libraries include instrumentation provided by their vendor.
2. **Manual instrumentation** — Use the [OpenTelemetry-Swift APIs](manual-instrumentation.md) to create spans, metrics, and logs.

## SDK compatibility [supported-technologies]

EDOT iOS requires the following minimum versions:

- {applies_to}`edot_ios: ga 2.4.0` OpenTelemetry-Swift `2.5.2` and OpenTelemetry-Swift Core `2.5.1`
- {applies_to}`edot_ios: ga 2.1-2.3` OpenTelemetry-Swift `2.4.1` and OpenTelemetry-Swift Core `2.3.0`
