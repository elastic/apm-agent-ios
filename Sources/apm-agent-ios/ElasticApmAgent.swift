#if !os(watchOS)
import CrashReporter
#endif
import Foundation
import NIO
import OpenTelemetryApi
import OpenTelemetrySdk
import os.log
import Logging

public class ElasticApmAgent {
 public static let name = "apm-agent-ios"

  public static func start(
    with configuration: AgentConfiguration,
    _ instrumentationConfiguration: InstrumentationConfiguration = InstrumentationConfiguration()
  ) {
    start(with: configuration, instrumentationConfiguration, clockSynchronizer: .shared)
  }

  static func start(
    with configuration: AgentConfiguration,
    _ instrumentationConfiguration: InstrumentationConfiguration,
    clockSynchronizer: NTPClockSynchronizer,
    exporters: OpenTelemetryInitializer.Exporters? = nil
  ) {
    var configuration = configuration
    if !configuration.enableAgent {
      os_log("Elastic APM Agent has been disabled.")
      return
    }
    let endpointResolution = configuration.resolveExportEndpoint()
    if let warning = endpointResolution.warning {
      os_log("%{public}@", type: .default, warning)
    }
    guard let endpoint = endpointResolution.url else {
      os_log(
        "%{public}@",
        type: .error,
        endpointResolution.validationMessage ?? AgentConfiguration.exportEndpointValidationMessage
      )
      return
    }
    configuration.setResolvedExportUrl(endpoint)
    clockSynchronizer.start()

    instance = ElasticApmAgent(
      configuration: configuration, instrumentationConfiguration: instrumentationConfiguration,
      exporters: exporters)
  }

  @available(
    *,
    deprecated,
    message: "Build a configuration with AgentConfigBuilder.withExportUrl(_:) and call ElasticApmAgent.start(with:)."
  )
  public static func start() {
    ElasticApmAgent.start(with: AgentConfiguration())
  }

  public class func shared() -> ElasticApmAgent? {
    instance
  }

  /// Hands pending log records to the exporter and waits for an export already in progress.
  /// Call where blocking is acceptable.
  public static func flushLogRecords() {
    guard let agent = shared() else { return }
    SessionManager.instance.flushSessionStarts()
    agent.openTelemetry.flushLogRecords()
  }

  private static let instanceLock = NSLock()
  private static var storedInstance: ElasticApmAgent?
  static var instance: ElasticApmAgent? {
    get {
      instanceLock.lock()
      defer { instanceLock.unlock() }
      return storedInstance
    }
    set {
      instanceLock.lock()
      let previous = storedInstance
      storedInstance = newValue
      instanceLock.unlock()
      // Releasing an agent can shut down its event loop; keep that outside the lock.
      withExtendedLifetime(previous) {}
    }
  }

  let group: EventLoopGroup

  let instrumentation: InstrumentationWrapper

  #if !os(watchOS)
  let crashManager: CrashManager?
  #endif

  let crashLogExporter: LogRecordExporter

  let agentConfigManager: AgentConfigManager

  let openTelemetry: OpenTelemetryInitializer

  let sessionSampler: SessionSampler

  let crashConfig = CrashManagerConfiguration()

  private init(
    configuration: AgentConfiguration, instrumentationConfiguration: InstrumentationConfiguration,
    exporters: OpenTelemetryInitializer.Exporters?
  ) {
    let resource = AgentResource.get(configuration: configuration)

    crashConfig.sessionId = SessionManager.instance.session(false)
    #if os(iOS) && !targetEnvironment(macCatalyst)
      crashConfig.networkStatus = NetworkStatusManager().lastStatus
    #endif // os(iOS) && !targetEnvironment(macCatalyst)

    _ = SessionManager.instance.session()  // initialize session
    agentConfigManager = AgentConfigManager(
      resource: resource,
 config: configuration,
      instrumentationConfig: instrumentationConfiguration,
      logger: Logging.Logger(label: "Elastic.ConfigManager")
    )

    sessionSampler = SessionSampler({
      if let rate = CentralConfig().data.sampleRate {
        return rate
      }
      return configuration.sampleRate
    })

    instrumentation = InstrumentationWrapper(config: agentConfigManager)

    group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    openTelemetry = OpenTelemetryInitializer(group: group, sessionSampler: sessionSampler, exporters: exporters)

      if agentConfigManager.agent.connectionType == .grpc {
        crashLogExporter = openTelemetry.initialize(agentConfigManager)
      } else {
        crashLogExporter = openTelemetry.initializeWithHttp(agentConfigManager)
      }

    SessionManager.instance.startEvents(logger: OpenTelemetry.instance.loggerProvider
      .loggerBuilder(instrumentationScopeName: "co.elastic.session").build())

    #if !os(watchOS)
    if instrumentationConfiguration.enableCrashReporting {
      crashManager = CrashManager(
        resource: resource,
        logExporter: crashLogExporter,
        useLegacyAttributeNames: configuration.useLegacyAttributeNames,
        logFilters: configuration.logFilters)
    } else {
      crashManager = nil
    }
    #endif

    os_log("Initializing Elastic APM Agent.")

    instrumentation.initalize()

    #if !os(watchOS)
    if agentConfigManager.instrumentation.enableCrashReporting {
      crashManager?.initializeCrashReporter(configuration: crashConfig)
    }
    #endif
  }

  deinit {
    // swiftlint:disable:next force_try
    try! group.syncShutdownGracefully()

  }
}
