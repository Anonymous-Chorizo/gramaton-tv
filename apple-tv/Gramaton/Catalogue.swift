import Foundation

extension String {
  func match(_ expression: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: expression),
      let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
      let range = Range(match.range(at: 1), in: self)
    else { return nil }
    return String(self[range])
  }
}
extension HTML {
  func firstText(_ path: String, inside node: xmlNodePtr? = nil) -> String {
    nodes(path, in: node).first.map { value($0) } ?? ""
  }
  func textWithClass(_ name: String, inside node: xmlNodePtr? = nil) -> String {
    firstText(
      ".//*[contains(concat(' ',normalize-space(@class),' '),' \(name) ')]",
      inside: node ?? xmlDocGetRootElement(document))
  }
}
struct Shelf: Identifiable {
  let id: String
  var items: [Movie] = []
  var listing: URL?
}
struct Listing {
  var shelves: [Shelf] = []
  var sorts: [String] = []
  var genres: [String] = []
  var next: Int?
  var token = ""
  var items: [Movie] { shelves.flatMap(\.items) }
}
struct CatalogueFilter: Hashable {
  var sort = ""
  var genre = ""
  var query = ""
  var type = ""
}

extension Library {
  func siteURL(_ raw: String, from base: URL) -> URL? {
    guard !raw.isEmpty, let url = URL(string: raw, relativeTo: base)?.absoluteURL,
      url.scheme == "https", url.host == Self.origin.host
    else { return nil }
    return url
  }
  func form(_ path: String, _ fields: [String: String]) -> URLRequest {
    var request = URLRequest(
      url: Self.origin.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = "POST"
    request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var components = URLComponents()
    components.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
    request.httpBody = Data(
      (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    return request
  }
  func parseListing(_ html: HTML, url: URL, home: Bool) -> Listing {
    let sections = [
      "whatchlist-title": "Watchlist", "popular-this-week": "Popular This Week",
      "recently-added-titles": "Recently Added", "new-series-title": "Recent Episodes",
      "favorites-list-title": "Favorites", "top-releases-this-year-title": "",
    ]
    var result = Listing()
    var shelf = Shelf(id: home ? "Featured" : "Titles")
    var seen = Set<URL>()
    let container =
      home ? nil : html.nodes("//*[contains(concat(' ',@class,' '),' item-container ')]").first
    let scope = container ?? xmlDocGetRootElement(html.document)
    for node in html.nodes(".//*[@id or self::a[@href]]", in: scope) {
      if home, let section = sections[html.value(node, "id")] {
        result.shelves.append(shelf)
        let name =
          section.isEmpty
          ? html.value(node).components(separatedBy: "View All")[0].trimmingCharacters(
            in: .whitespacesAndNewlines) : section
        shelf = Shelf(id: name)
        if let more = html.nodes(".//a[contains(@class,'view_all')]", in: node).first {
          shelf.listing = siteURL(html.value(more, "href"), from: url)
        }
        seen.removeAll()
        continue
      }
      guard String(cString: node.pointee.name) == "a",
        let id = siteURL(html.value(node, "href"), from: url),
        id.path.range(of: #"^/(movies|series)/\d+[^/]*/?$"#, options: .regularExpression) != nil,
        !seen.contains(id)
      else { continue }
      let box =
        html.nodes(
          "ancestor::*[contains(concat(' ',normalize-space(@class),' '),' item ')][1]", in: node
        ).first ?? node
      guard let img = html.nodes(".//img", in: box).first else { continue }
      let title = [html.value(img, "alt"), html.firstText(".//h2", inside: box), html.value(node)]
        .first { !$0.isEmpty }
      guard let title else { continue }
      let art = [html.value(img, "data-src"), html.value(img, "src")].first { !$0.isEmpty }
      shelf.items.append(
        Movie(
          id: id, title: title,
          poster: art.flatMap { URL(string: $0, relativeTo: url)?.absoluteURL },
          year: html.textWithClass("mf-year", inside: box),
          genre: html.textWithClass("movie-genre", inside: box),
          synopsis: html.textWithClass("featured-plot", inside: box)))
      seen.insert(id)
    }
    result.shelves.append(shelf)
    result.sorts = html.nodes(
      "//*[contains(@class,'sortby-filter')]//*[contains(@class,'option-value')]"
    ).map { html.value($0) }
    result.genres = html.nodes("//*[contains(@class,'genre-filter')]//input[@value]").map {
      html.value($0, "value").replacingOccurrences(of: "_", with: " ")
    }
    if let link = html.nodes(
      "//a[@data-type='next' and not(ancestor::*[contains(concat(' ',@class,' '),' disabled ')])] | //a[normalize-space(.)='Next' and not(ancestor::*[contains(concat(' ',@class,' '),' disabled ')])]"
    ).first {
      result.next = html.value(link, "onclick").match(#"\((\d+)\)"#).flatMap(Int.init)
    }
    result.token =
      html.nodes("//script[not(@src)]").lazy.compactMap {
        html.value($0).match(#"\btoken_key\s*=\s*["']([^"']+)["']"#)
      }.first ?? ""
    return result
  }
  func listing(_ url: URL, filter: CatalogueFilter, page number: Int = 1, previous: Listing? = nil)
    async throws -> Listing
  {
    let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let home = path.isEmpty && filter.query.isEmpty
    let initial: Listing
    if let previous {
      initial = previous
    } else {
      initial = try await read(url) { parseListing($0, url: url, home: home) }
    }
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    var effective = filter
    if effective.sort.isEmpty { effective.sort = query.first { $0.name == "sortby" }?.value ?? "" }
    if effective.genre.isEmpty {
      effective.genre = query.first { $0.name == "genres" }?.value ?? ""
    }
    if number == 1 && effective == CatalogueFilter() { return initial }
    let isList = ["watchlist", "favorites"].contains(path)
    var fields = ["page": String(number), "token": initial.token]
    if !isList {
      fields.merge([
        "loadmovies": "showData",
        "type": filter.query.isEmpty ? (path == "series" ? "tv" : "movie") : filter.type,
        "abc": "", "quality": "", "sortby": effective.sort, "genres": effective.genre,
        "q": filter.query,
      ]) { _, new in new }
    }
    let endpoint =
      isList
      ? path
      : (path == "movies" && filter.query.isEmpty ? "index/loadmoviesnew" : "index/loadmovies")
    var result = try await page(form(endpoint, fields)) { html in
      guard html.nodes("//form[@name='login']").isEmpty else {
        signedIn = false
        throw Failure("Please sign in again.")
      }
      return parseListing(html, url: url, home: false)
    }
    if !filter.query.isEmpty && (!filter.type.isEmpty || !filter.genre.isEmpty) {
      for index in result.shelves.indices {
        result.shelves[index].items.removeAll { movie in
          if !filter.type.isEmpty && movie.id.path.hasPrefix("/series/") != (filter.type == "tv") {
            return true
          }
          if filter.genre.isEmpty { return false }
          let genres = movie.genre.components(separatedBy: ",").map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
          }
          return !genres.contains(filter.genre.lowercased())
            && !(filter.genre == "Science Fiction" && genres.contains("sci-fi"))
        }
      }
    }
    result.token = initial.token
    result.sorts = initial.sorts
    result.genres = initial.genres
    return result
  }
  func favorite(_ id: String, selected: Bool) async throws {
    let (data, response) = try await session.data(
      for: form(selected ? "favorites/add" : "favorites/remove", ["id": id]))
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw Failure("Could not update Favorites. Try again.")
    }
    if !data.isEmpty, let html = try? HTML(data) {
      defer { xmlFreeDoc(html.document) }
      if !html.nodes("//form[@name='login']").isEmpty { throw Failure("Please sign in again.") }
    }
    favoritesRevision += 1
  }
  func isFavorite(_ movie: Movie) async throws -> Bool {
    let url = Self.origin.appendingPathComponent("favorites")
    var list = try await listing(url, filter: .init())
    var page = 1
    while true {
      if list.items.contains(where: { $0.id.path == movie.id.path }) { return true }
      guard let next = list.next, next > page else { return false }
      page = next
      try Task.checkCancellation()
      list = try await listing(url, filter: .init(), page: page, previous: list)
    }
  }
}

extension Library {
  func suggestions(_ query: String) async throws -> [Movie] {
    struct Suggestion: Decodable {
      let title: String
      let link: String
      let poster: String?
    }
    var parts = URLComponents(
      url: Self.origin.appendingPathComponent("search/auto"), resolvingAgainstBaseURL: false)!
    parts.queryItems = [.init(name: "c", value: "no"), .init(name: "q", value: query)]
    var request = URLRequest(url: parts.url!)
    request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      return []
    }
    var seen = Set<URL>()
    return try JSONDecoder().decode([Suggestion].self, from: data).prefix(8).compactMap { item in
      guard let id = siteURL(item.link, from: Self.origin),
        id.path.range(of: #"^/(movies|series)/\d"#, options: .regularExpression) != nil,
        seen.insert(id).inserted
      else { return nil }
      return Movie(
        id: id, title: item.title,
        poster: item.poster.flatMap { URL(string: $0, relativeTo: Self.origin)?.absoluteURL })
    }
  }
}
