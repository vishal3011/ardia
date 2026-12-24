import Foundation
import Network
import Synchronization
import Testing
import UIKit
import WebKit
@testable import ArdiaWeb

@Suite("StopProbe", .serialized, .timeLimit(.minutes(15)))
struct StopProbe {
  static func wait(_ seconds: Double = 4, _ isTrue: () -> Bool) async -> Bool {
    let deadline = Date.now.addingTimeInterval(seconds)
    while Date.now < deadline {
      if isTrue() { return true }
      try? await Task.sleep(for: .milliseconds(1))
    }
    return isTrue()
  }

  static func short(_ url: URL?) -> String { url.map { ($0.host() == "localhost" ? "OTHER" : "") + $0.path() + ($0.fragment().map { "#" + $0 } ?? "") } ?? "nil" }

  static func look(_ tab: WebTab) -> String {
    let view = tab.webView
    let list = view?.backForwardList
    return "state \(short(tab.state.url)) \(tab.state.isLoading) | web \(short(view?.url)) \(view?.isLoading ?? false) p \(view?.estimatedProgress ?? -1) | committed \(short(tab.lastCommittedURL)) back \((list?.backList ?? []).map { short($0.url) }) current \(short(list?.currentItem?.url)) forward \((list?.forwardList ?? []).map { short($0.url) })"
  }

  enum Next: String, CaseIterable { case again, other, sameSite, reload, back, link, linkOther, desktop }

  struct Shape {
    var name: String
    var history: [String] = ["/home"]
    var isRestored = false
    var delays: [Int]
    var next: Next?
    var gap = 0
    var hasPull = false
    var act: (WebTab, StopSite) async -> Void
  }

  final class Seen {
    var stopped: Int?
    var stateEnded: Int?
    var webEnded: Int?
    var hidden = 0
  }

  static var results: [String] = []
  static let variant = ProcessInfo.processInfo.environment["STOP_VARIANT"] ?? "?"

  static func run(_ shape: Shape, delay: Int) async throws {
    let site = try await StopSite()
    let scratch = try Scratch()
    defer { scratch.remove() }
    let session = ClearOnLeavingTests.session(in: scratch.root)
    var tab = WebTab(id: "probe", isPrivate: false, url: nil, title: "", session: session)
    tab.makeLive()
    var problems = ""
    for path in shape.history {
      let url = site.at(path)
      tab.load(url)
      if !(await wait { tab.lastCommittedURL == url && (path == "/busy" ? tab.state.progress > 0.3 : !tab.state.isLoading) }) { problems += " SETUP FAILED \(path)" }
    }
    if shape.isRestored {
      tab.saveState()
      let start = tab.lastCommittedURL
      tab.discard()
      await session.sessions.flushed()
      tab = WebTab(id: "probe", isPrivate: false, url: start, title: "", session: session)
      if shape.name != "restore itself" {
        tab.makeLive()
        _ = await wait { tab.lastCommittedURL == start && !tab.state.isLoading }
      }
    }
    try? await Task.sleep(for: .milliseconds(40))
    site.hold()
    let began = Date.now
    func now() -> Int { Int(Date.now.timeIntervalSince(began) * 1000) }
    var lines: [String] = []
    let note: (String) -> Void = { lines.append("PROBE     \(now()) \($0)") }
    WebTab.probe = note
    defer {
      WebTab.probe = nil
      withExtendedLifetime(session) { tab.discard() }
    }
    let seen = Seen()
    let watching = Task {
      var last = ""
      while !Task.isCancelled {
        let view = tab.webView
        let isWebLoading = view?.isLoading ?? false
        let line = "~ state \(short(tab.state.url)) \(tab.state.isLoading) web \(short(view?.url)) \(isWebLoading) p \(view?.estimatedProgress ?? -1)"
        if line != last { note(line); last = line }
        if let stopped = seen.stopped {
          if !tab.state.isLoading { seen.stateEnded = seen.stateEnded ?? now() - stopped }
          if !isWebLoading { seen.webEnded = seen.webEnded ?? now() - stopped }
        }
        if isWebLoading, !tab.state.isLoading { seen.hidden += 1 }
        try? await Task.sleep(for: .microseconds(500))
      }
    }
    await shape.act(tab, site)
    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
    let committed = tab.lastCommittedURL
    let gone = short(tab.state.url)
    note("STOP \(look(tab))")
    seen.stopped = now()
    tab.stopLoading()
    if !tab.state.isLoading { seen.stateEnded = 0 }
    if tab.webView?.isLoading != true { seen.webEnded = 0 }
    note("sync \(look(tab)) retrying \(tab.state.isRetrying) refreshing \(tab.webView?.scrollView.refreshControl?.isRefreshing ?? false)")
    if shape.hasPull { problems += " \(pull(tab)) retrying \(tab.state.isRetrying)" }
    let title = "\(shape.name) stop+\(delay)" + (shape.next.map { " then \($0.rawValue)+\(shape.gap)" } ?? "")
    if let next = shape.next {
      if shape.gap > 0 { try? await Task.sleep(for: .milliseconds(shape.gap)) }
      let expected: String
      switch next {
      case .again: tab.load(site.at(gone)); expected = gone
      case .other: tab.load(site.at("OTHER/y")); expected = "OTHER/y"
      case .sameSite: tab.load(site.at("/y")); expected = "/y"
      case .reload: tab.reload(); expected = "any"
      case .back: tab.goBack(); expected = "/first"
      case .desktop: tab.setDesktopSite(true); expected = "any"
      case .link:
        _ = try? await tab.webView?.evaluateJavaScript("location.href = '/linked'; 1")
        expected = "/linked"
      case .linkOther:
        _ = try? await tab.webView?.evaluateJavaScript("location.href = '\(site.at("OTHER/linked"))'; 1")
        expected = "OTHER/linked"
      }
      note("NEXT \(look(tab))")
      try? await Task.sleep(for: .milliseconds(60))
      seen.hidden = 0
      let shows = tab.state.isLoading
      let shown = short(tab.state.url)
      try? await Task.sleep(for: .milliseconds(440))
      let stillShows = tab.state.isLoading
      let unseen = seen.hidden
      let asked = site.asked
      site.release()
      let opened = await wait(1.2) { short(tab.lastCommittedURL) == expected && !tab.state.isLoading && tab.webView?.isLoading == false }
      if expected == "any" { try? await Task.sleep(for: .milliseconds(200)) }
      note("AFTER \(look(tab))")
      results.append("SUMMARY \(title) | at 60 ms shows \(shows) \(shown), at 500 ms \(stillShows), hidden \(unseen) | opened \(expected == "any" ? short(tab.lastCommittedURL) : "\(opened)") | end state \(short(tab.state.url)) \(tab.state.isLoading) web \(short(tab.webView?.url)) \(tab.webView?.isLoading ?? false) | asked \(asked)\(problems)")
    } else {
      _ = await wait(0.6) { seen.webEnded != nil }
      try? await Task.sleep(for: .milliseconds(max(0, 480 - (now() - (seen.stopped ?? 0)))))
      let asked = site.asked
      let requests = tab.state.requests.count
      site.release()
      try? await Task.sleep(for: .milliseconds(200))
      note("RESULT \(look(tab))")
      let isOpened = tab.lastCommittedURL != committed
      results.append("SUMMARY \(title) | state ended \(seen.stateEnded.map { "\($0) ms" } ?? "NEVER") | web ended \(seen.webEnded.map { "\($0) ms" } ?? "NEVER") | \(isOpened ? "OPENED" : "not opened") | end state \(short(tab.state.url)) \(tab.state.isLoading) web \(short(tab.webView?.url)) \(tab.webView?.isLoading ?? false) | asked \(asked) | requests \(requests) failure \(tab.state.failure.map { "\($0.kind)" } ?? "no")\(problems)")
    }
    watching.cancel()
    print("PROBE == \(title)\n" + lines.joined(separator: "\n"))
  }

  static func started(_ tab: WebTab, _ url: URL) async {
    var hasStarted = false
    let note = WebTab.probe
    WebTab.probe = { note?($0); if $0.hasPrefix("START") { hasStarted = true } }
    tab.load(url)
    _ = await wait(1) { hasStarted }
    WebTab.probe = note
  }

  static let openOther: (WebTab, StopSite) async -> Void = { tab, site in tab.load(site.at("OTHER/x")) }
  static let openSame: (WebTab, StopSite) async -> Void = { tab, site in tab.load(site.at("/x")) }

  @Test func a_plain() async throws {
    try await Self.all([
      Shape(name: "open other site", delays: [0, 5, 20, 100, 250, 400], act: Self.openOther),
      Shape(name: "restored, open other site", isRestored: true, delays: [20, 200], act: Self.openOther),
      Shape(name: "first load of a tab", history: [], delays: [0, 50, 200], act: Self.openOther),
      Shape(name: "open same site", delays: [0, 2, 10], act: Self.openSame),
      Shape(name: "reload", delays: [0, 5]) { tab, _ in tab.reload() },
      Shape(name: "back to other site", history: ["OTHER/x0", "/home"], delays: [0]) { tab, _ in tab.goBack() },
      Shape(name: "restored, back to other site", history: ["OTHER/x0", "/home"], isRestored: true, delays: [0, 50, 200]) { tab, _ in tab.goBack() },
      Shape(name: "restore itself", history: ["OTHER/x0", "/home"], isRestored: true, delays: [0, 40, 300]) { tab, _ in
        tab.makeLive()
        _ = await Self.wait { tab.state.isLoading }
      },
    ], rounds: 2)
  }

  @Test func b_replacing() async throws {
    try await Self.all([
      Shape(name: "A provisional, open B other site", delays: [0, 50]) { tab, site in
        await Self.started(tab, site.at("/a"))
        tab.load(site.at("OTHER/x"))
      },
      Shape(name: "A provisional, open B same site", delays: [0, 2]) { tab, site in
        await Self.started(tab, site.at("/a"))
        tab.load(site.at("/x"))
      },
      Shape(name: "A other site provisional, open B", delays: [0, 50]) { tab, site in
        await Self.started(tab, site.at("OTHER/a"))
        tab.load(site.at("/x"))
      },
      Shape(name: "A not started, open B other site", delays: [0, 50]) { tab, site in
        tab.load(site.at("/a"))
        tab.load(site.at("OTHER/x"))
      },
      Shape(name: "first load A, open B", history: [], delays: [0, 50]) { tab, site in
        tab.load(site.at("OTHER/a"))
        try? await Task.sleep(for: .milliseconds(30))
        tab.load(site.at("/x"))
      },
    ], rounds: 2)
  }

  @Test func f_again() async throws {
    try await Self.all([
      Shape(name: "stopped, another opened, Stop again", delays: [0, 20]) { tab, site in
        tab.load(site.at("OTHER/x"))
        try? await Task.sleep(for: .milliseconds(20))
        tab.stopLoading()
        try? await Task.sleep(for: .milliseconds(20))
        tab.load(site.at("OTHER/y"))
      },
      Shape(name: "first load stopped, another opened, Stop again", history: [], delays: [0, 20]) { tab, site in
        tab.load(site.at("OTHER/x"))
        try? await Task.sleep(for: .milliseconds(20))
        tab.stopLoading()
        try? await Task.sleep(for: .milliseconds(20))
        tab.load(site.at("OTHER/y"))
      },
      Shape(name: "stopped, swipe back, Stop again", history: ["OTHER/x0", "/home"], isRestored: true, delays: [20]) { tab, site in
        tab.load(site.at("OTHER/x"))
        try? await Task.sleep(for: .milliseconds(20))
        tab.stopLoading()
        try? await Task.sleep(for: .milliseconds(20))
        tab.webView?.goBack()
      },
      Shape(name: "stopped, then swipe back", history: ["OTHER/x0", "/home"], isRestored: true, delays: [900]) { tab, site in
        tab.load(site.at("OTHER/x"))
        try? await Task.sleep(for: .milliseconds(20))
        tab.stopLoading()
        try? await Task.sleep(for: .milliseconds(20))
        tab.webView?.goBack()
        site.release()
      },
      Shape(name: "policy cancels a stopped load, then the page opens one", history: [], delays: [900]) { tab, site in
        tab.load(site.at("/" + String(repeating: "x", count: 33 * 1024)))
        try? await Task.sleep(for: .milliseconds(50))
        tab.stopLoading()
        try? await Task.sleep(for: .milliseconds(500))
        site.release()
        tab.webView?.load(URLRequest(url: site.at("/y")))
      },
    ], rounds: 2)
  }

  @Test func g_atOnce() async throws {
    let both: (WebTab, StopSite) async -> Void = { tab, site in
      tab.load(site.at("/a"))
      tab.load(site.at("/x"))
    }
    try await Self.all([
      Shape(name: "first load A and B at once", history: [], delays: [0, 50], act: both),
      Shape(name: "first load A and B at once", history: [], delays: [0], next: .again, gap: 0, act: both),
      Shape(name: "first load A and B at once", history: [], delays: [0], next: .again, gap: 600, act: both),
      Shape(name: "A and B at once", delays: [0], next: .again, gap: 600, act: both),
      Shape(name: "A and B at once", delays: [0], next: .link, gap: 600, act: both),
    ], rounds: 3)
  }

  struct Row {
    var name: String
    var history = ["/first", "/home"]
    var isRestored = false
    var prepare: (@MainActor (WebTab) async -> Void)?
    var open: (@MainActor (WebTab, StopSite) async -> Void)?
    var stop: Int? = 20
    var gaps = [0, 5, 100]
    var next: @MainActor (WebTab, StopSite) async -> Void
    var follow: (@MainActor (WebTab) -> Void)?
    var isPrivate = false
    var isAwake = false
  }

  static func script(_ tab: WebTab, _ source: String) async {
    _ = try? await tab.webView?.evaluateJavaScript(source + "; 1")
  }

  static func back(_ tab: WebTab, _: StopSite) async { tab.goBack() }
  static let forward: @MainActor (WebTab) -> Void = { $0.goForward() }

  static func swipe(_ tab: WebTab, _: StopSite) async { tab.webView?.goBack() }
  static let link: @MainActor (WebTab, StopSite) async -> Void = { tab, site in await Self.script(tab, "location.href = '\(site.at("OTHER/linked"))'") }
  static let restoredBack: @MainActor (WebTab, StopSite) async -> Void = { tab, site in
    site.release()
    tab.makeLive()
    _ = await Self.settle(tab)
    site.hold()
    tab.goBack()
  }

  @Test func q_open() async throws {
    try await Self.lists([
      Row(name: "open other, Back", stop: nil, gaps: [0, 100, 300, 400, 700], next: Self.back, follow: Self.forward),
      Row(name: "open other, Forward", history: Self.three, prepare: Self.toMiddle, stop: nil, gaps: [20, 600], next: { tab, _ in tab.goForward() }, follow: { $0.goBack() }),
      Row(name: "open same site, Back", open: { tab, site in tab.load(site.at("/x")) }, stop: nil, gaps: [0, 200], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func r_page() async throws {
    let busy: @MainActor (WebTab) async -> Void = { tab in await Self.script(tab, "history.pushState({}, '', '/moved')") }
    try await Self.lists([
      Row(name: "link other, Back", open: Self.link, stop: nil, gaps: [0, 20, 100, 600], next: Self.back, follow: Self.forward),
      Row(name: "open other, Back within the page", history: ["/first"], prepare: Self.push, stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward),
      Row(name: "link other, Back within the page", history: ["/first"], prepare: Self.push, open: Self.link, stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward),
      Row(name: "busy page, Back within the page", history: ["/busy"], prepare: busy, open: { _, _ in }, stop: nil, gaps: [0], next: Self.back),
    ])
  }

  @Test func s_steps() async throws {
    let other = ["/zero", "/first", "OTHER/x0", "/home"], same = ["/zero", "/first", "/x0", "/home"]
    try await Self.lists([
      Row(name: "Back to slow other, Back", history: other, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [50, 700], next: Self.back, follow: Self.forward),
      Row(name: "Back to slow same site, Back", history: same, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [1, 300], next: Self.back, follow: Self.forward),
      Row(name: "Back to slow other, Forward", history: other, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [50, 700], next: { tab, _ in tab.goForward() }),
    ])
  }

  @Test func t_swipe() async throws {
    try await Self.lists([
      Row(name: "open other, swipe back", stop: nil, gaps: [20, 100, 600], next: Self.swipe, follow: Self.forward),
      Row(name: "link other, swipe back", open: Self.link, stop: nil, gaps: [50, 600], next: Self.swipe, follow: Self.forward),
      Row(name: "open other, swipe back within the page", history: ["/first"], prepare: Self.push, stop: nil, gaps: [20, 600], next: Self.swipe, follow: Self.forward),
      Row(name: "Back to slow other, swipe back", history: ["/zero", "/first", "OTHER/x0", "/home"], isRestored: true, open: Self.restoredBack, stop: nil, gaps: [50, 700], next: Self.swipe, follow: Self.forward),
    ])
  }

  static func settle(_ tab: WebTab) async -> String {
    let isSettled = await wait(1.5) { !tab.state.isLoading && tab.webView?.isLoading == false }
    try? await Task.sleep(for: .milliseconds(200))
    let list = tab.webView?.backForwardList
    return "\(isSettled ? "" : "STILL LOADING ")\(short(tab.lastCommittedURL)) shows \(short(tab.state.url)) back \((list?.backList ?? []).map { short($0.url) }) current \(short(list?.currentItem?.url)) forward \((list?.forwardList ?? []).map { short($0.url) })"
  }

  static func run(_ row: Row, gap: Int) async throws {
    let site = try await StopSite()
    let scratch = try Scratch()
    defer { scratch.remove() }
    let session = ClearOnLeavingTests.session(in: scratch.root)
    var tab = WebTab(id: "probe", isPrivate: row.isPrivate, url: nil, title: "", session: session)
    tab.makeLive()
    var problem = ""
    for path in row.history {
      tab.load(site.at(path))
      if !(await wait { tab.lastCommittedURL == site.at(path) && (path == "/busy" ? tab.state.progress > 0.3 : !tab.state.isLoading) }) { problem += " SETUP FAILED" }
    }
    await row.prepare?(tab)
    if row.isRestored {
      tab.saveState()
      let start = tab.lastCommittedURL
      tab.discard()
      await session.sessions.flushed()
      tab = WebTab(id: "probe", isPrivate: row.isPrivate, url: start, title: "", session: session)
    }
    if row.history.last != "/busy" { _ = await settle(tab) }
    site.hold()
    let began = Date.now
    var lines: [String] = []
    let note: (String) -> Void = { lines.append("PROBE     \(Int(Date.now.timeIntervalSince(began) * 1000)) \($0)") }
    WebTab.probe = note
    defer {
      WebTab.probe = nil
      withExtendedLifetime(session) { tab.discard() }
    }
    let watching = Task {
      var last = ""
      while !Task.isCancelled {
        let line = "~ \(look(tab))"
        if line != last { note(line); last = line }
        try? await Task.sleep(for: .milliseconds(1))
      }
    }
    let pinging = Task {
      while row.isAwake, !Task.isCancelled {
        Task { _ = try? await tab.webView?.evaluateJavaScript("1") }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
    defer { pinging.cancel() }
    if let open = row.open { await open(tab, site) } else { await openOther(tab, site) }
    if let stop = row.stop {
      if stop > 0 { try? await Task.sleep(for: .milliseconds(stop)) }
      note("STOP")
      tab.stopLoading()
    }
    if gap > 0 { try? await Task.sleep(for: .milliseconds(gap)) }
    note("NEXT")
    await row.next(tab, site)
    try? await Task.sleep(for: .milliseconds(450))
    let asked = site.asked
    let questions = tab.state.requests.count
    site.release()
    var result = "LIST \(variant) \(row.name) +\(gap)\(problem) | \(await settle(tab)) | asked \(asked) questions \(questions)"
    if let follow = row.follow {
      note("FOLLOW")
      follow(tab)
      try? await Task.sleep(for: .milliseconds(30))
      result += " | then \(await settle(tab))"
    }
    watching.cancel()
    print("PROBE == \(variant) \(row.name) +\(gap)\n" + lines.joined(separator: "\n"))
    results.append(result)
  }

  static func lists(_ rows: [Row]) async throws {
    let rounds = Int(ProcessInfo.processInfo.environment["STOP_ROUNDS"] ?? "") ?? 3
    for row in rows { for gap in row.gaps { for _ in 0..<rounds { try await run(row, gap: gap) } } }
    print(results.map { "PROBE " + $0 }.joined(separator: "\n"))
    results = []
  }

  static func push(_ tab: WebTab) async {
    await script(tab, "history.pushState({}, '', '/moved')")
    _ = await settle(tab)
  }
  static func toMiddle(_ tab: WebTab) async {
    tab.goBack()
    try? await Task.sleep(for: .milliseconds(30))
    _ = await settle(tab)
  }
  static let three = ["/first", "/home", "/last"]

  static let toOther: @MainActor (WebTab, StopSite) async -> Void = { tab, site in tab.load(site.at("OTHER/x")) }
  static func follow(link path: String, wait: Int = 0) -> @MainActor (WebTab, StopSite) async -> Void {
    { tab, site in
      await script(tab, "location.href = '\(site.at(path))'")
      if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
    }
  }

  @Test func u_part() async throws {
    let toPart: @MainActor (WebTab, StopSite) async -> Void = { tab, _ in await Self.script(tab, "location.href = '#part'") }
    try await Self.lists([
      Row(name: "fetching page, link to #part, Back", history: ["/first", "/busy"], open: toPart, stop: nil, gaps: [0, 20, 300], next: Self.back, follow: Self.forward),
      Row(name: "loaded page, link to #part, Back", open: toPart, stop: nil, gaps: [0, 20], next: Self.back, follow: Self.forward),
      Row(name: "fetching page, typed #part, Back", history: ["/first", "/busy"], open: { tab, site in tab.load(URL(string: site.at("/busy").absoluteString + "#part")!) }, stop: nil, gaps: [20, 300], next: Self.back, follow: Self.forward),
      Row(name: "link to other site's #part, Back", open: Self.follow(link: "OTHER/x#part"), stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward),
      Row(name: "open other site's #part, Back", open: { tab, site in tab.load(site.at("OTHER/x#part")) }, stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func v_download() async throws {
    let refused: @MainActor (WebTab, StopSite) async -> Void = { tab, site in
      site.release()
      await Self.script(tab, "history.pushState({}, '', '/moved')")
      await Self.script(tab, "location.href = '\(site.at("/tofile"))'")
      _ = await Self.wait { !tab.state.requests.isEmpty }
      Self.note("questions \(tab.state.requests.count)")
      tab.state.cancelRequests()
      try? await Task.sleep(for: .milliseconds(300))
      Self.note("refused, web loading \(tab.webView?.isLoading ?? false)")
      site.hold()
    }
    let asking: (String) -> @MainActor (WebTab, StopSite) async -> Void = { path in
      { tab, site in
        site.release()
        await Self.script(tab, "location.href = '\(site.at(path))'")
        _ = await Self.wait { !tab.state.requests.isEmpty }
        Self.note("questions \(tab.state.requests.count)")
        site.hold()
      }
    }
    try await Self.lists([
      Row(name: "download link, Back", open: Self.follow(link: "/file"), stop: nil, gaps: [0, 20, 600], next: Self.back, follow: Self.forward),
      Row(name: "download link on other site, Back", open: Self.follow(link: "OTHER/file"), stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward),
      Row(name: "download question shown, Back", open: asking("/file"), stop: nil, gaps: [50], next: Self.back, follow: Self.forward),
      Row(name: "download question shown for other site, Back", open: asking("OTHER/file"), stop: nil, gaps: [50], next: Self.back, follow: Self.forward),
      Row(name: "fetching page, redirected download refused, Back within the page", history: ["/first", "/busy"], open: refused, stop: nil, gaps: [0], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func w_private() async throws {
    try await Self.lists([
      Row(name: "Incognito, open other, Back", stop: nil, gaps: [20, 100, 600], next: Self.back, follow: Self.forward, isPrivate: true),
      Row(name: "Incognito, link other, Back", open: Self.link, stop: nil, gaps: [100, 600], next: Self.back, follow: Self.forward, isPrivate: true),
      Row(name: "Incognito, open other, Forward", history: Self.three, prepare: Self.toMiddle, stop: nil, gaps: [20, 600], next: { tab, _ in tab.goForward() }, follow: { $0.goBack() }, isPrivate: true),
    ])
  }

  @Test func x_redirect() async throws {
    try await Self.lists([
      Row(name: "link redirected to other, Back", open: Self.follow(link: "/redirect"), stop: nil, gaps: [20, 150, 700], next: Self.back, follow: Self.forward),
      Row(name: "open redirected to other, Back", open: { tab, site in tab.load(site.at("/redirect")) }, stop: nil, gaps: [20, 700], next: Self.back, follow: Self.forward),
      Row(name: "fetching page reached by a redirect, Back within the page", open: { tab, site in
        site.release()
        await Self.script(tab, "location.href = '\(site.at("/tobusy"))'")
        _ = await Self.wait { tab.lastCommittedURL == site.at("/busy") && tab.state.progress > 0.3 }
        await Self.script(tab, "history.pushState({}, '', '/moved')")
        site.hold()
      }, stop: nil, gaps: [50], next: Self.back, follow: Self.forward),
      Row(name: "fetching page reached by a cross-site redirect, Back within the page", open: { tab, site in
        site.release()
        await Self.script(tab, "location.href = '\(site.at("/tootherbusy"))'")
        _ = await Self.wait { tab.lastCommittedURL == site.at("OTHER/busy") && tab.state.progress > 0.3 }
        await Self.script(tab, "history.pushState({}, '', '/moved')")
        site.hold()
      }, stop: nil, gaps: [50], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func y_busy() async throws {
    let busy = ["/first", "/busy"]
    try await Self.lists([
      Row(name: "fetching page, open other, Back", history: busy, stop: nil, gaps: [0, 5, 20, 100, 600], next: Self.back, follow: Self.forward),
      Row(name: "fetching page, link other, Back", history: busy, open: Self.link, stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func y_within() async throws {
    let busy = ["/first", "/busy"]
    let push: @MainActor (WebTab) async -> Void = { tab in await Self.script(tab, "history.pushState({}, '', '/moved')") }
    try await Self.lists([
      Row(name: "fetching page, open other, Back within the page", history: busy, prepare: push, stop: nil, gaps: [5, 100, 600], next: Self.back, follow: Self.forward),
      Row(name: "fetching page, Back within the page", history: busy, prepare: push, open: { _, _ in }, stop: nil, gaps: [0], next: Self.back, follow: Self.forward),
      Row(name: "fetching page, new-window link, Back within the page", history: busy, prepare: push, open: { tab, site in await Self.script(tab, "window.open('\(site.at("OTHER/new"))')") }, stop: nil, gaps: [50], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func z_more() async throws {
    try await Self.lists([
      Row(name: "slow Reload, Back", open: { tab, _ in tab.reload() }, stop: nil, gaps: [0, 100, 600], next: Self.back, follow: Self.forward),
      Row(name: "restored tab still opening, Back", isRestored: true, open: { tab, _ in
        tab.makeLive()
        _ = await Self.wait { tab.state.isLoading }
      }, stop: nil, gaps: [5, 100, 600], next: Self.back, follow: Self.forward),
      Row(name: "link other, then another link, Back", open: { tab, site in
        await Self.follow(link: "OTHER/a", wait: 600)(tab, site)
        await Self.follow(link: "OTHER/b")(tab, site)
      }, stop: nil, gaps: [20, 100, 600], next: Self.back, follow: Self.forward),
      Row(name: "open other, two Backs", history: ["/zero", "/first", "/home"], stop: nil, gaps: [100, 600], next: { tab, _ in
        tab.goBack()
        try? await Task.sleep(for: .milliseconds(150))
        tab.goBack()
      }, follow: Self.forward),
      Row(name: "open other, Back, Stop", stop: nil, gaps: [100, 600], next: { tab, _ in
        tab.goBack()
        tab.stopLoading()
      }, follow: Self.forward),
    ])
  }

  static let sameBefore: [String] = ["/zero", "/first", "/x0", "/home"]
  @Test func aa_twice() async throws {
    try await Self.lists([Row(name: "Back to slow same site, Back", history: Self.sameBefore, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [0, 1, 3], next: Self.back)])
  }
  @Test func ab_twiceSlower() async throws {
    try await Self.lists([Row(name: "Back to slow same site, Back", history: Self.sameBefore, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [10, 30, 100], next: Self.back)])
  }
  @Test func ac_redirect() async throws {
    try await Self.lists([Row(name: "link redirected to other, Back", open: Self.follow(link: "/redirect"), stop: nil, gaps: [5, 10, 20, 40], next: Self.back)])
  }
  @Test func ad_within() async throws {
    try await Self.lists([Row(name: "fetching page, open other, Back within the page", history: ["/first", "/busy"], prepare: { tab in await Self.script(tab, "history.pushState({}, '', '/moved')") }, stop: nil, gaps: [2, 5, 10, 20], next: Self.back)])
  }
  @Test func ae_early() async throws {
    try await Self.lists([
      Row(name: "open other, Back", stop: nil, gaps: [2, 5, 10], next: Self.back),
      Row(name: "link other, Back", open: Self.link, stop: nil, gaps: [2, 5], next: Self.back),
    ])
  }

  @Test func af_blank() async throws {
    try await Self.lists([Row(name: "fetching page, _blank link, Back within the page", history: ["/first", "/busy"], prepare: { tab in await Self.script(tab, "history.pushState({}, '', '/moved')") }, open: { tab, site in
      await Self.script(tab, "(() => { const a = document.createElement('a'); a.href = '\(site.at("OTHER/new"))'; a.target = '_blank'; document.body.append(a); a.click() })()")
    }, stop: nil, gaps: [50], next: Self.back)])
  }

  static func controls(_ isAwake: Bool) -> [Row] {
    let nothing: @MainActor (WebTab, StopSite) async -> Void = { _, _ in }
    let name = isAwake ? "kept awake, " : ""
    return [
      Row(name: name + "nothing waiting, Back within the page", history: ["/first"], prepare: Self.push, open: nothing, stop: nil, gaps: [20, 600], next: Self.back, follow: Self.forward, isAwake: isAwake),
      Row(name: name + "nothing waiting, Back", open: nothing, stop: nil, gaps: [600], next: Self.back, follow: Self.forward, isAwake: isAwake),
      Row(name: name + "open other, Back within the page", history: ["/first"], prepare: Self.push, stop: nil, gaps: [100, 600], next: Self.back, follow: Self.forward, isAwake: isAwake),
      Row(name: name + "link other, Back within the page", history: ["/first"], prepare: Self.push, open: Self.link, stop: nil, gaps: [600], next: Self.back, follow: Self.forward, isAwake: isAwake),
      Row(name: name + "open same site, Back", open: { tab, site in tab.load(site.at("/x")) }, stop: nil, gaps: [200], next: Self.back, follow: Self.forward, isAwake: isAwake),
      Row(name: name + "open other, Forward", history: Self.three, prepare: Self.toMiddle, stop: nil, gaps: [600], next: { tab, _ in tab.goForward() }, follow: { $0.goBack() }, isAwake: isAwake),
    ]
  }
  @Test func ag_idle() async throws { try await Self.lists(Self.controls(false)) }
  @Test func ah_awake() async throws { try await Self.lists(Self.controls(true)) }

  @Test func ai_slow() async throws {
    let other = ["/zero", "/first", "OTHER/x0", "/home"]
    try await Self.lists([
      Row(name: "kept awake, Back to slow other, Back", history: other, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [50, 700], next: Self.back, follow: Self.forward, isAwake: true),
      Row(name: "kept awake, Back to slow other, Forward", history: other, isRestored: true, open: Self.restoredBack, stop: nil, gaps: [50, 700], next: { tab, _ in tab.goForward() }, isAwake: true),
      Row(name: "kept awake, link other, Back", open: Self.link, stop: nil, gaps: [100, 600], next: Self.back, follow: Self.forward, isAwake: true),
    ])
  }

  @Test func aj_repair() async throws {
    let other = ["/zero", "/first", "OTHER/x0", "/home"]
    let forward: @MainActor (WebTab, StopSite) async -> Void = { tab, _ in tab.goForward() }
    let loadThenBack: @MainActor (WebTab, StopSite) async -> Void = { tab, site in
      tab.load(site.at("OTHER/y"))
      try? await Task.sleep(for: .milliseconds(150))
      tab.goBack()
    }
    try await Self.lists([
      Row(name: "slow Back stopped, Back", history: other, isRestored: true, open: Self.restoredBack, stop: 700, gaps: [0, 2, 10, 60], next: Self.back, follow: Self.forward),
      Row(name: "slow Back stopped, Forward", history: other, isRestored: true, open: Self.restoredBack, stop: 700, gaps: [0, 10], next: forward),
      Row(name: "slow Back stopped, open other, Back", history: other, isRestored: true, open: Self.restoredBack, stop: 700, gaps: [0, 60], next: loadThenBack, follow: Self.forward),
    ])
  }

  @Test func an_redirectWithin() async throws {
    let opens: @MainActor (WebTab, StopSite) async -> Void = { tab, site in tab.load(site.at("/redirect")) }
    try await Self.lists([
      Row(name: "link redirected to other, Back within the page", history: ["/first"], prepare: Self.push, open: Self.follow(link: "/redirect"), stop: nil, gaps: [5, 10, 20, 60, 300, 700], next: Self.back, follow: Self.forward),
      Row(name: "open redirected to other, Back within the page", history: ["/first"], prepare: Self.push, open: opens, stop: nil, gaps: [5, 10, 20, 60, 300, 700], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func ap_redirectStopped() async throws {
    try await Self.lists([
      Row(name: "link redirected to other, Stop, Back within the page", history: ["/first"], prepare: Self.push, open: Self.follow(link: "/redirect"), stop: 60, gaps: [0, 100], next: Self.back, follow: Self.forward),
      Row(name: "link redirected to other, Back within the page, then link", history: ["/first"], prepare: Self.push, open: Self.follow(link: "/redirect"), stop: nil, gaps: [60], next: { tab, site in
        tab.goBack()
        try? await Task.sleep(for: .milliseconds(200))
        await Self.link(tab, site)
      }, follow: { $0.goBack() }),
      Row(name: "link redirected to other, Back within the page, Reload", history: ["/first"], prepare: Self.push, open: Self.follow(link: "/redirect"), stop: nil, gaps: [60], next: { tab, _ in
        tab.goBack()
        try? await Task.sleep(for: .milliseconds(200))
        tab.reload()
      }),
    ])
  }

  @Test func ao_redirectAcross() async throws {
    let opens: @MainActor (WebTab, StopSite) async -> Void = { tab, site in tab.load(site.at("/redirect")) }
    try await Self.lists([
      Row(name: "link redirected to other, Back", open: Self.follow(link: "/redirect"), stop: nil, gaps: [5, 10, 20, 60, 300, 700], next: Self.back, follow: Self.forward),
      Row(name: "open redirected to other, Back", open: opens, stop: nil, gaps: [5, 10, 20, 60, 300, 700], next: Self.back, follow: Self.forward),
    ])
  }

  @Test func h_back() async throws {
    try await Self.lists([
      Row(name: "Stop, Back", next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "Stop, Forward", history: Self.three, prepare: Self.toMiddle, next: { tab, _ in tab.goForward() }, follow: { $0.goBack() }),
      Row(name: "Stop, Back within the page", history: ["/first"], prepare: Self.push, gaps: [0, 100], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
    ])
  }

  @Test func i_swipe() async throws {
    try await Self.lists([
      Row(name: "Stop, swipe back", next: { tab, _ in tab.webView?.goBack() }, follow: { $0.goForward() }),
      Row(name: "Stop, swipe forward", history: Self.three, prepare: Self.toMiddle, gaps: [5], next: { tab, _ in tab.webView?.goForward() }, follow: { $0.goBack() }),
      Row(name: "Stop, swipe back within the page", history: ["/first"], prepare: Self.push, gaps: [5], next: { tab, _ in tab.webView?.goBack() }, follow: { $0.goForward() }),
      Row(name: "No Stop, Back", stop: nil, gaps: [20, 100], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "No Stop, Back within the page", history: ["/first"], prepare: Self.push, stop: nil, gaps: [20], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
    ])
  }

  @Test func k_edges() async throws {
    try await Self.lists([
      Row(name: "same site Stop+0, Back", open: { tab, site in tab.load(site.at("/x")) }, stop: 0, gaps: [0, 5], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "restored tab stopped, Back", isRestored: true, open: { tab, _ in
        tab.makeLive()
        _ = await Self.wait { tab.state.isLoading }
      }, stop: 40, gaps: [0, 100], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "Back to other site stopped, Back again", history: ["/first", "OTHER/x0", "/home"], open: { tab, _ in tab.goBack() }, stop: 0, gaps: [0], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "Stop at 0, Back", stop: 0, gaps: [0], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "Stop, Back with nowhere to go", history: ["/home"], gaps: [0], next: { tab, _ in tab.goBack() }),
      Row(name: "restored tab, open other site, Stop, Back", isRestored: true, open: { tab, site in
        site.release()
        tab.makeLive()
        _ = await Self.settle(tab)
        site.hold()
        tab.load(site.at("OTHER/x"))
      }, gaps: [0, 100], next: { tab, _ in tab.goBack() }, follow: { $0.goForward() }),
      Row(name: "Stop, Back, Stop", gaps: [0], next: { tab, _ in
        tab.goBack()
        tab.stopLoading()
      }, follow: { $0.goBack() }),
    ])
  }

  @Test func j_loads() async throws {
    try await Self.lists([
      Row(name: "Stop, same address", gaps: [0, 100], next: { tab, site in tab.load(site.at("OTHER/x")) }),
      Row(name: "Stop, another address", gaps: [0, 100], next: { tab, site in tab.load(site.at("OTHER/y")) }),
      Row(name: "Stop, Reload", gaps: [0, 100], next: { tab, _ in tab.reload() }),
      Row(name: "Stop, Desktop Site", gaps: [0, 100], next: { tab, _ in tab.setDesktopSite(true) }),
      Row(name: "Stop, same-site link", gaps: [0, 100], next: { tab, _ in await Self.script(tab, "location.href = '/linked'") }),
      Row(name: "Stop, other-site link", gaps: [0, 100], next: { tab, site in await Self.script(tab, "location.href = '\(site.at("OTHER/linked"))'") }),
    ])
  }

  @Test func c_next() async throws {
    let first = ["/first", "/home"]
    var shapes: [Shape] = []
    for next in Next.allCases {
      shapes.append(Shape(name: "open other site", history: first, delays: [20], next: next, gap: 0, act: Self.openOther))
      shapes.append(Shape(name: "open other site", history: first, delays: [20], next: next, gap: 100, act: Self.openOther))
    }
    for next in [Next.again, .reload, .link] {
      shapes.append(Shape(name: "open other site", history: first, delays: [20], next: next, gap: 600, act: Self.openOther))
    }
    for next in [Next.again, .reload, .link, .other] {
      shapes.append(Shape(name: "open same site", history: first, delays: [0], next: next, gap: 0, act: Self.openSame))
      shapes.append(Shape(name: "open same site", history: first, delays: [0], next: next, gap: 5, act: Self.openSame))
    }
    for next in [Next.again, .other, .reload] {
      shapes.append(Shape(name: "first load of a tab", history: [], delays: [50], next: next, gap: 0, act: Self.openOther))
      shapes.append(Shape(name: "first load of a tab", history: [], delays: [50], next: next, gap: 600, act: Self.openOther))
    }
    for next in [Next.again, .other, .reload] {
      shapes.append(Shape(name: "restore itself", history: first, isRestored: true, delays: [40], next: next, gap: 0) { tab, _ in
        tab.makeLive()
        _ = await Self.wait { tab.state.isLoading }
      })
    }
    try await Self.all(shapes, rounds: 1)
  }

  @Test func d_page() async throws {
    try await Self.all([
      Shape(name: "page opens other site", delays: [5, 50, 200]) { tab, site in
        _ = try? await tab.webView?.evaluateJavaScript("location.href = '\(site.at("OTHER/x"))'; 1")
      },
      Shape(name: "swipe back to other site", history: ["OTHER/x0", "/home"], isRestored: true, delays: [0, 50]) { tab, _ in
        tab.webView?.goBack()
      },
      Shape(name: "back within a page still loading", history: ["/busy"], delays: [0, 30]) { tab, _ in
        _ = try? await tab.webView?.evaluateJavaScript("history.pushState({}, '', '/moved'); 1")
        tab.goBack()
      },
      Shape(name: "part of a page still loading", history: ["/busy"], delays: [0, 30]) { tab, site in
        tab.load(URL(string: site.at("/busy").absoluteString + "#part")!)
      },
      Shape(name: "policy cancels, first load", history: [], delays: [50]) { tab, site in
        tab.load(site.at("/" + String(repeating: "x", count: 33 * 1024)))
      },
      Shape(name: "policy cancels", delays: [0]) { tab, site in
        tab.load(site.at("/" + String(repeating: "x", count: 33 * 1024)))
      },
      Shape(name: "download", delays: [0]) { tab, site in tab.load(site.at("/file")) },
      Shape(name: "download other site", delays: [50]) { tab, site in tab.load(site.at("OTHER/file")) },
      Shape(name: "pull to refresh", delays: [0], hasPull: true) { tab, _ in
        guard let control = tab.webView?.scrollView.refreshControl else { return }
        control.beginRefreshing()
        tab.perform(NSSelectorFromString("pulledToRefresh:"), with: control)
        Self.note("pulled, \(Self.pull(tab))")
      },
      Shape(name: "retry", delays: [0, 1], hasPull: true) { tab, _ in
        tab.load(URL(string: "http://localhost:9/")!)
        _ = await Self.wait { tab.state.failure != nil }
        Self.note("failure \(tab.state.failure.map { "\($0.kind)" } ?? "none")")
        tab.reload()
        Self.note("retrying \(tab.state.isRetrying)")
      },
    ], rounds: 2)
  }

  static func pull(_ tab: WebTab) -> String {
    let hold = Mirror(reflecting: tab).children.first { $0.label == "refreshHold" }?.value as? PullRefreshHold
    return "holds pull \(hold.map { "\($0.isHolding)" } ?? "?") refreshing \(tab.webView?.scrollView.refreshControl?.isRefreshing ?? false)"
  }

  static func note(_ line: String) { WebTab.probe?(line) }

  static func crash(_ tab: WebTab, _ key: String) {
    guard let view = tab.webView, let pid = view.value(forKey: key) as? Int32, pid > 0 else { return note("no process for \(key)") }
    note("kill \(key) \(kill(pid, SIGKILL))")
  }

  @Test func e_crash() async throws {
    try await Self.all([
      Shape(name: "crash of the page while a Stop is held", delays: [20], next: .again, gap: 600) { tab, site in
        tab.load(site.at("OTHER/x"))
        Task {
          try? await Task.sleep(for: .milliseconds(60))
          Self.crash(tab, "_webProcessIdentifier")
        }
      },
      Shape(name: "crash of the page, Stop only", delays: [20]) { tab, site in
        tab.load(site.at("OTHER/x"))
        Task {
          try? await Task.sleep(for: .milliseconds(60))
          Self.crash(tab, "_webProcessIdentifier")
        }
      },
      Shape(name: "crash of the page, first load", history: [], delays: [20]) { tab, site in
        tab.load(site.at("OTHER/x"))
        Task {
          try? await Task.sleep(for: .milliseconds(60))
          Self.crash(tab, "_webProcessIdentifier")
        }
      },
    ], rounds: 2)
  }

  static func all(_ shapes: [Shape], rounds: Int) async throws {
    for shape in shapes { for delay in shape.delays { for _ in 0..<rounds { try await run(shape, delay: delay) } } }
    print(results.map { "PROBE " + $0 }.joined(separator: "\n"))
    results = []
  }
}

nonisolated final class StopSite: Sendable {
  private struct Traffic {
    var isHolding = false
    var asked: [String] = []
    var held: [(NWConnection, String)] = []
  }

  private let queue = DispatchQueue(label: "stop-site")
  private let listener: NWListener
  private let traffic = Mutex(Traffic())
  private let port: UInt16

  init() async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: parameters)
    self.listener = listener
    let (states, reports) = AsyncStream.makeStream(of: NWListener.State.self)
    listener.stateUpdateHandler = { reports.yield($0) }
    let (connections, arrivals) = AsyncStream.makeStream(of: NWConnection.self)
    listener.newConnectionHandler = { arrivals.yield($0) }
    listener.start(queue: queue)
    for await state in states {
      if case .failed(let error) = state { throw error }
      if case .ready = state { break }
    }
    port = try #require(listener.port).rawValue
    Task { [weak self] in for await connection in connections { self?.accept(connection) } }
  }

  deinit { listener.cancel() }

  func at(_ path: String) -> URL {
    let isOther = path.hasPrefix("OTHER")
    return URL(string: "http://\(isOther ? "localhost" : "127.0.0.1"):\(port)\(path.replacing("OTHER", with: ""))")!
  }

  var asked: [String] { traffic.withLock { $0.asked } }
  func hold() { traffic.withLock { $0.isHolding = true; $0.asked = [] } }

  func release() {
    let held = traffic.withLock { traffic in
      traffic.isHolding = false
      defer { traffic.held = [] }
      return traffic.held
    }
    for (connection, path) in held { show(path, on: connection) }
  }

  private func accept(_ connection: NWConnection) {
    connection.start(queue: queue)
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
      let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ")
      guard let self, words.count > 1 else { return connection.cancel() }
      let path = String(words[1])
      if path == "/never" { return }
      if path == "/redirect" { return self.send("302 Found", "Location: \(self.at("OTHER/x"))", "", on: connection) }
      if let target = ["/tobusy": "/busy", "/tootherbusy": "OTHER/busy", "/tofile": "/file"][path] { return self.send("302 Found", "Location: \(self.at(target))", "", on: connection) }
      if path.contains("favicon") || path.contains("touch-icon") { return self.send("404 Not Found", "X-A: b", "", on: connection) }
      let waits = self.traffic.withLock { traffic in
        traffic.asked.append(path)
        if traffic.isHolding { traffic.held.append((connection, path)) }
        return traffic.isHolding
      }
      if !waits { self.show(path, on: connection) }
    }
  }

  private func show(_ path: String, on connection: NWConnection) {
    let header = path == "/file" ? "Content-Type: application/zip\r\nContent-Disposition: attachment" : "Content-Type: text/html"
    send("200 OK", header, "<title>\(path)</title>\(path)" + (path == "/busy" ? "<img src='/never'>" : ""), on: connection)
  }

  private func send(_ status: String, _ header: String, _ body: String, on connection: NWConnection) {
    let head = "HTTP/1.1 \(status)\r\n\(header)\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
    connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
  }
}
