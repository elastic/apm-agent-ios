# CI end-to-end test

The end-to-end test runs the integration app in an iOS Simulator and confirms
that its telemetry reaches Elasticsearch through an Elastic Agent OTLP
endpoint.

## What it validates

The test:

1. Starts Elasticsearch and the OTLP endpoint as native macOS processes.
2. Builds the integration app in Release configuration with a dSYM.
3. Installs and launches the app in a fresh iOS Simulator.
4. Finds the app's span, log record, and metric in Elasticsearch.
5. Verifies that the SDK's OTLP export requests produced no URLSession spans.
6. Terminates the base launch, relaunches the app in crash mode, and verifies
   that the process exits.
7. Relaunches the app normally and finds the persisted `app.crash` event in
   Elasticsearch.
8. Verifies the service name, service version, and `agent.name=iOS/swift` on
   each base-signal document.
9. Verifies that the crash event has non-empty `exception.type` and
   `exception.stacktrace` attributes.

Every query includes a unique `test.run_id` resource attribute. The harness
passes that attribute on every launch so the persisted crash event remains
scoped to the run that produced it.

## Run locally

The test requires macOS, Xcode with an iOS Simulator runtime, `curl`, `jq`,
`nc`, `shasum`, and `tar`. No container runtime is required.

Run this command from the repository root:

```sh
.github/scripts/e2e-test/e2e_test.sh
```

The first run downloads the pinned Elasticsearch and Elastic Agent archives to
the ignored `.ci-cache/` directory. Set `ELASTIC_VERSION` to test another
matching version.

## Hosted budget and timing

The hosted E2E job has a 60-minute budget, including setup, the Release build,
telemetry assertions, cleanup, and artifact upload. Other script deadlines
remain independent of that job budget.

UTC `START` and `END` markers bracket build/install and each cleanup phase:
simulator teardown, owned service-process shutdown, and temporary build/runtime
removal. Each `END` includes elapsed seconds. Success is printed before the
EXIT trap runs; use the cleanup markers to account for time after assertions.
A start marker without its end can locate an interrupted phase. Forced runner
termination can prevent cleanup completion and artifact upload.

## Artifacts

Results and diagnostics remain under `build/e2e/` after the run. They include:

- Elasticsearch and OTLP endpoint logs.
- Base-launch, crash-launch, and relaunch standard output and standard error,
  plus Simulator logs on failure.
- The query for each assertion.
- The latest Elasticsearch response for each assertion.
- The Elasticsearch document matched by each assertion.
