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

#if os(iOS)
import Foundation
import UIKit
import os.log

/// Detects destination view controllers. The resolver runs on the main thread and must be fast.
public final class ViewControllerScreenTrackingStrategy: ScreenTrackingStrategy {
  private let resolver: (UIViewController) -> String?
  private var recorder: ScreenRecorder?
  private let screens = NSMapTable<UIViewController, ScreenState>.weakToStrongObjects()
  private var currentScreen: ScreenState?
  // UIKit callbacks and all strategy state are confined to the main thread.
  private static var active: ViewControllerScreenTrackingStrategy?
  private static var pendingLoadKey: UInt8 = 0

  public init(
    resolver: @escaping (UIViewController) -> String? = ViewControllerScreenTrackingStrategy.defaultResolver
  ) {
    self.resolver = resolver
  }

  public static func defaultResolver(_ viewController: UIViewController) -> String? {
    guard !isContainer(viewController) else { return nil }
    if let parent = viewController.parent, !isContainer(parent) { return nil }
    let bundle = Bundle(for: type(of: viewController))
    if bundle.bundleURL.path.contains("/System/Library/") { return nil }
    return String(describing: type(of: viewController))
  }

  public func start(recorder: ScreenRecorder) {
    Self.onMain {
      _ = Self.installed
      self.recorder = recorder
      Self.active = self
    }
  }

  static func disable() {
    onMain { active = nil }
  }

  private static func onMain(_ action: @escaping () -> Void) {
    if Thread.isMainThread {
      action()
    } else {
      DispatchQueue.main.async(execute: action)
    }
  }

  private static func isContainer(_ controller: UIViewController) -> Bool {
    controller is UINavigationController || controller is UITabBarController
      || controller is UISplitViewController || controller is UIPageViewController
  }

  private func viewLoaded(_ controller: UIViewController) {
    guard screens.object(forKey: controller) == nil, let recorder else { return }
    let state = ScreenState()
    screens.setObject(state, forKey: controller)
    guard let name = resolver(controller) else { return }
    state.name = name
    currentScreen = state
    let load = recorder.startScreenLoad(name)
    if state.appeared {
      load.end()
    } else {
      objc_setAssociatedObject(
        controller, &Self.pendingLoadKey, PendingLoad(load), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
  }

  private func viewAppeared(_ controller: UIViewController) {
    guard let state = screens.object(forKey: controller), let name = state.name else { return }
    state.appeared = true
    objc_setAssociatedObject(controller, &Self.pendingLoadKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    currentScreen = state
    recorder?.setCurrentScreen(name)
  }

  private func viewDisappeared(_ controller: UIViewController) {
    guard let state = screens.object(forKey: controller), currentScreen === state else { return }
    var ancestor: UIViewController? = controller
    while let candidate = ancestor {
      if candidate.isBeingDismissed {
        guard let previous = visibleScreen(candidate.presentingViewController),
              let name = previous.name else { return }
        currentScreen = previous
        recorder?.setCurrentScreen(name)
        return
      }
      ancestor = candidate.parent
    }
  }

  private func visibleScreen(_ controller: UIViewController?) -> ScreenState? {
    guard let controller else { return nil }
    if let navigation = controller as? UINavigationController {
      return visibleScreen(navigation.topViewController)
    }
    if let tabs = controller as? UITabBarController {
      return visibleScreen(tabs.selectedViewController)
    }
    return screens.object(forKey: controller)
  }

  private final class ScreenState {
    var name: String?
    var appeared = false
  }

  // The controller owns this guard; cleanup touches only the thread-safe load handle.
  private final class PendingLoad {
    private let load: ScreenLoad

    init(_ load: ScreenLoad) {
      self.load = load
    }

    deinit {
      load.end()
    }
  }

  private static let installed: Void = {
    do {
      let loadSelector = #selector(UIViewController.viewDidLoad)
      let load = try MethodSwizzler<
        @convention(c) (UIViewController, Selector) -> Void,
        @convention(block) (UIViewController) -> Void
      >(selector: loadSelector, klass: UIViewController.self)
      load.swap { previous in { controller in
        active?.viewLoaded(controller)
        previous(controller, loadSelector)
      } }
      let appearSelector = #selector(UIViewController.viewDidAppear(_:))
      let appear = try MethodSwizzler<
        @convention(c) (UIViewController, Selector, Bool) -> Void,
        @convention(block) (UIViewController, Bool) -> Void
      >(selector: appearSelector, klass: UIViewController.self)
      appear.swap { previous in { controller, animated in
        previous(controller, appearSelector, animated)
        active?.viewAppeared(controller)
      } }
      let disappearSelector = #selector(UIViewController.viewDidDisappear(_:))
      let disappear = try MethodSwizzler<
        @convention(c) (UIViewController, Selector, Bool) -> Void,
        @convention(block) (UIViewController, Bool) -> Void
      >(selector: disappearSelector, klass: UIViewController.self)
      disappear.swap { previous in { controller, animated in
        previous(controller, disappearSelector, animated)
        active?.viewDisappeared(controller)
      } }
    } catch {
      os_log("Unable to initialize screen tracking: %{public}@", type: .error, String(describing: error))
    }
  }()
}
#endif
