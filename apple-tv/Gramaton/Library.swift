import Combine
import Foundation

struct HTML {
  let document: xmlDocPtr
  init(_ data: Data) throws {
    guard
      let doc = data.withUnsafeBytes({ bytes in
        htmlReadMemory(
          bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count), nil, "UTF-8",
          Int32(
            HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        )
      })
    else { throw Failure("Gramaton returned an unreadable page.") }
    document = doc
  }
  // Nodes are consumed synchronously while the caller owns the document.
  func nodes(_ path: String, in parent: xmlNodePtr? = nil) -> [xmlNodePtr] {
    guard let context = xmlXPathNewContext(document) else { return [] }
    defer { xmlXPathFreeContext(context) }
    context.pointee.node = parent
    guard let result = xmlXPathEvalExpression(path, context) else { return [] }
    defer { xmlXPathFreeObject(result) }
    guard let set = result.pointee.nodesetval, let table = set.pointee.nodeTab else { return [] }
    return (0..<Int(set.pointee.nodeNr)).compactMap { table[$0] }
  }
  func value(_ node: xmlNodePtr, _ attribute: String? = nil) -> String {
    let pointer = attribute.map { xmlGetProp(node, $0) } ?? xmlNodeGetContent(node)
    guard let pointer else { return "" }
    defer { xmlFree(pointer) }
    return String(cString: pointer).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
struct Movie: Identifiable, Hashable, Codable {
  let id: URL
  let title: String
  let poster: URL?
  var year = ""
  var genre = ""
  var synopsis = ""
}
struct Episode: Identifiable {
  let id: URL
  let season: Int
  let number: String
  let title: String
  var thumbnail: URL?
}
private struct PlayerLink: Decodable { let v: String }
struct Details {
  var plot = ""
  var year = ""
  var genre = ""
  var rating = ""
  var runtime = ""
  var cast = ""
  var imdb = ""
  var trailer: URL?
  var poster: URL?
  var backdrop: URL?
  var favoriteID: String?
  var season: Int?
  var number: Int?
  var sources: [URL] = []
  var episodes: [Episode] = []
}
private final class SiteRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(
      request.url?.scheme == "https" && request.url?.host == "gramaton.io" ? request : nil)
  }
}
@MainActor final class Library: ObservableObject {
  static let origin = URL(string: "https://gramaton.io")!
  @Published var signedIn = false
  @Published var watchlist =
    (UserDefaults.standard.data(forKey: "savedTitles").flatMap {
      try? JSONDecoder().decode([Movie].self, from: $0)
    }) ?? []
  @Published var favoritesRevision = 0
  func toggleSaved(_ movie: Movie) {
    if watchlist.contains(where: { $0.id.path == movie.id.path }) {
      watchlist.removeAll { $0.id.path == movie.id.path }
    } else {
      watchlist.insert(movie, at: 0)
    }
    UserDefaults.standard.set(try? JSONEncoder().encode(watchlist), forKey: "savedTitles")
  }
  let session: URLSession
  init(configuration: URLSessionConfiguration = .default) {
    session = URLSession(
      configuration: configuration, delegate: SiteRedirects(), delegateQueue: nil)
  }

  func page<T>(_ request: URLRequest, parse: (HTML) throws -> T) async throws -> T {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw Failure("Gramaton could not open this page. Try again.")
    }
    let html = try HTML(data)
    defer { xmlFreeDoc(html.document) }
    return try parse(html)
  }
  func authenticate(username: String? = nil, password: String = "") async throws {
    if let username {
      var request = URLRequest(url: Self.origin.appendingPathComponent("session/userlogin"))
      request.httpMethod = "POST"
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      let safe = CharacterSet.alphanumerics
      let fields = [("username", username), ("password", password)]
      request.httpBody = Data(
        fields.map { key, value in
          key + "=" + (value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
        }.joined(separator: "&").utf8)
      try await page(request) { _ in () }
    }
    let active = try await page(
      URLRequest(url: Self.origin, cachePolicy: .reloadIgnoringLocalCacheData)
    ) {
      $0.nodes("//form[@name='login']//input[@type='password']").isEmpty
    }
    signedIn = active
    if !active && username != nil {
      throw Failure("Sign-in failed. Check your username and password.")
    }
  }
  func signOut() {
    for cookie in HTTPCookieStorage.shared.cookies ?? []
    where ["gramaton.io", ".gramaton.io"].contains(cookie.domain) {
      HTTPCookieStorage.shared.deleteCookie(cookie)
    }
    signedIn = false
  }
  func read<T>(_ url: URL, parse: (HTML) -> T) async throws -> T {
    try await page(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)) { html in
      guard html.nodes("//form[@name='login']//input[@type='password']").isEmpty else {
        signedIn = false
        throw Failure("Please sign in again.")
      }
      return parse(html)
    }
  }
  private struct PlaybackReply: Decodable {
    struct Stream: Decodable { let file: String }
    let jwplayer: [Stream]
  }

  // The site fills its player menu after the document loads. Read the
  // bootstrap values from this page so the request uses its current session.
  private func playbackRequest(_ html: HTML, page: URL, selected: Details) -> URLRequest? {
    let scripts = html.nodes("//script[not(@src)]").map { html.value($0) }.joined(separator: "\n")
    func capture(_ pattern: String) -> String? {
      guard let regex = try? NSRegularExpression(pattern: pattern),
        let match = regex.firstMatch(
          in: scripts, range: NSRange(scripts.startIndex..., in: scripts)),
        let range = Range(match.range(at: 1), in: scripts)
      else { return nil }
      return String(scripts[range])
    }
    guard let endpoint = capture(#"url:\s*["'](/movies/getMovieLink|/series/getTvLink)["']"#),
      let id = capture(#"\bvar\s+videoId\s*=\s*["']([0-9]+)["']"#),
      let token = capture(#"\bvar\s+token_key\s*=\s*["']([^"']+)["']"#),
      let pid = capture(#"\bvar\s+oPid\s*=\s*["']([^"']*)["']"#),
      var parts = URLComponents(
        url: Self.origin.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false)
    else { return nil }
    parts.queryItems = [
      .init(name: "id", value: id), .init(name: "token", value: token),
      .init(name: "oPid", value: pid),
    ]
    if endpoint == "/series/getTvLink" {
      guard let season = selected.season.map(String.init),
        let episode = selected.number.map(String.init)
      else { return nil }
      parts.queryItems?.append(contentsOf: [
        .init(name: "s", value: season), .init(name: "e", value: episode),
      ])
    }
    parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(
      of: "+", with: "%2B")
    guard let url = parts.url else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue(page.absoluteString, forHTTPHeaderField: "Referer")
    request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    return request
  }

  func details(_ url: URL) async throws -> Details {
    let (initial, request) = try await read(url) { html in
      var details = Details()
      details.plot =
        html.nodes("//*[contains(concat(' ',@class,' '),' movie-description ')]").first.map {
          html.value($0)
        } ?? ""
      details.year = html.textWithClass("movie-date").match(#"((?:18|19|20)\d{2})"#) ?? ""
      details.genre = html.textWithClass("movie-genre")
      details.rating = html.textWithClass("imdb-rating")
      details.runtime = html.textWithClass("movie-time")
      for node in html.nodes("//script[@type='application/ld+json']") {
        guard let json = try? JSONSerialization.jsonObject(with: Data(html.value(node).utf8)) else {
          continue
        }
        let dict = json as? [String: Any]
        let objects =
          json as? [[String: Any]] ?? dict?["@graph"] as? [[String: Any]] ?? dict.map { [$0] } ?? []
        for info in objects
        where ["Movie", "TVSeries", "TVEpisode"].contains(info["@type"] as? String ?? "") {
          details.cast = (info["actor"] as? [[String: Any]] ?? []).compactMap {
            $0["name"] as? String
          }.joined(separator: ", ")
          let urls =
            info["sameAs"] as? [String] ?? [
              info["sameAs"] as? String ?? "", info["url"] as? String ?? "",
            ]
          details.imdb = urls.compactMap { $0.match(#"imdb\.com/title/(tt\d+)"#) }.first ?? ""
        }
      }
      func art(_ parent: String) -> URL? {
        guard
          let image = html.nodes(
            "//*[contains(concat(' ',@class,' '),' " + parent + " ')]//img[@src]"
          ).first
        else { return nil }
        return URL(string: html.value(image, "src"), relativeTo: url)?.absoluteURL
      }
      details.poster = art("movie-image")
      details.backdrop = art("video-standin")
      if let node = html.nodes(
        "//*[contains(@class,'extra')]//a[contains(@href,'youtube.com/watch')]"
      ).first,
        let trailer = URL(string: html.value(node, "href")), trailer.scheme == "https",
        trailer.host == "www.youtube.com"
      {
        details.trailer = trailer
      }
      if let add = html.nodes("//*[contains(@class,'favorites-add') and @onclick]").first {
        details.favoriteID = html.value(add, "onclick").match(#"addFavorite\(['"](\d+)['"]\)"#)
      }
      if url.path.hasPrefix("/series/") {
        let script = html.nodes("//script[not(@src)]").map { html.value($0) }.joined(
          separator: "\n")
        details.season = script.match(#"\bvar\s+season\s*=\s*['"]?(\d+)"#).flatMap(Int.init)
        details.number = script.match(#"\bvar\s+episode\s*=\s*['"]?(\d+)"#).flatMap(Int.init)
      }
      for link in html.nodes("//a[@href]") {
        guard let wrapper = URL(string: html.value(link, "href"), relativeTo: url)?.absoluteURL,
          wrapper.host == url.host,
          ["/player/native.html", "/player/videojs5.html"].contains(wrapper.path),
          let query = URLComponents(url: wrapper, resolvingAgainstBaseURL: false)?
            .percentEncodedQuery?.removingPercentEncoding,
          let payload = try? JSONDecoder().decode(PlayerLink.self, from: Data(query.utf8)),
          let source = URL(string: payload.v), source.scheme == "https",
          source.host?.hasSuffix(".gramaton.io") == true, !details.sources.contains(source)
        else { continue }
        details.sources.append(source)
      }
      for season in html.nodes(
        "//*[@id='tv-episodes-list-container']//ol[starts-with(@id,'season')]")
      {
        guard let number = Int(html.value(season, "id").dropFirst(6)) else { continue }
        for item in html.nodes(".//li[@data-episode]", in: season) {
          let episode = html.value(item, "data-episode")
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
          components?.queryItems = [
            .init(name: "season", value: String(number)), .init(name: "episode", value: episode),
          ]
          if let target = components?.url {
            let thumbnail = html.nodes(".//img[@src]", in: item).first.flatMap {
              URL(string: html.value($0, "src"), relativeTo: url)?.absoluteURL
            }
            details.episodes.append(Episode(
              id: target, season: number, number: episode, title: html.value(item),
              thumbnail: thumbnail))
          }
        }
      }
      if let selection = details.episodes.first(where: { $0.id == url }),
        let params = URLComponents(url: selection.id, resolvingAgainstBaseURL: false)?.queryItems
      {
        let selectedSeason = params.first { $0.name == "season" }?.value.flatMap(Int.init)
        let selectedEpisode = params.first { $0.name == "episode" }?.value.flatMap(Int.init)
        if selectedSeason != details.season || selectedEpisode != details.number {
          details.sources.removeAll()
        }
        details.season = selectedSeason
        details.number = selectedEpisode
      }
      return (
        details, details.sources.isEmpty ? playbackRequest(html, page: url, selected: details) : nil
      )
    }
    guard let request else { return initial }
    let (data, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
      let reply = try? JSONDecoder().decode(PlaybackReply.self, from: data)
    else {
      throw Failure("Gramaton could not load the player links. Try again.")
    }
    var details = initial
    for stream in reply.jwplayer {
      guard let source = URL(string: stream.file), source.scheme == "https",
        source.host?.hasSuffix(".gramaton.io") == true, !details.sources.contains(source)
      else { continue }
      details.sources.append(source)
    }
    return details
  }
}
