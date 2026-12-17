# Screen tracking internals

`DefaultScreenRecorder` owns the process-wide screen and open load through
atomic references. Signal creation reads those references and a load handle's
active context without acquiring a lock. Writers serialize state changes;
span creation and ending run outside that serialization because they can
invoke application interceptors and filters. Screen changes
schedule coalesced writes on a serial persistence queue outside watchOS.
Startup consumes and clears the preceding process's saved screen before
providers and strategies start. Crash emission uses that snapshot rather than
the live screen.

`ScreenTrackingTracerProvider` wraps the configured OpenTelemetry provider.
Its builders select an open load as the fallback parent before sampling,
without replacing an explicit parent, active span, or explicit root request.
The span and log processors own `app.screen.name` attributes.

On iOS, `ViewControllerScreenTrackingStrategy` installs `viewDidLoad`,
`viewDidAppear`, and `viewDidDisappear` hooks once. Each active strategy keeps
weak view-controller keys and resolves each controller once at load time. A destination starts an
`elastic.app.screen.load` span; its first appearance ends its own handle.
Every subsequent appearance makes that destination current. A new load also
ends the preceding open load through the recorder.

The default resolver excludes the four UIKit container types, children of
ordinary view controllers, and classes defined in Apple system frameworks.
Resolver calls and strategy state stay on the main thread. The core recorder,
load handles, and custom strategies also work on the other supported platforms.

The instrumentation configuration selects the strategy. Passing `nil` leaves
manual recording available. UIKit detection stays in the built-in strategy;
manual callers can report destinations that UIKit callbacks cannot identify.
