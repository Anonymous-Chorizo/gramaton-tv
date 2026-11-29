import CryptoKit
import Foundation
import NaturalLanguage

struct CaptionCue {
  let start: Double
  let end: Double
  let text: String
}
struct CaptionLookup {
  let title: String
  let year: String
  let imdb: String
  let episode: URL
  let season: Int?
  let number: Int?

  private struct Search: Decodable {
    struct Entry: Decodable {
      let id: String
      let name: String
      let releaseInfo: String?
    }
    let metas: [Entry]
  }
  private struct Tracks: Decodable {
    struct Track: Decodable {
      let lang: String
      let url: URL
    }
    let subtitles: [Track]
  }
  private func fetch(_ url: URL) async throws -> Data {
    let allowed = ["v3-cinemeta.strem.io", "subtitles.website", "www.subtitles.website"]
    guard url.scheme == "https", allowed.contains(url.host ?? "") else {
      throw Failure("Unsupported subtitle source.")
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.timeoutIntervalForRequest = 12
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let (stream, response) = try await session.bytes(from: url)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
      response.expectedContentLength <= 2_097_152
    else { throw Failure("Subtitle provider unavailable.") }
    var data = Data()
    for try await byte in stream {
      guard data.count < 2_097_152 else { throw Failure("Subtitle file is too large.") }
      data.append(byte)
    }
    return data
  }
  private func cues(_ data: Data, duration: Double) -> [CaptionCue]? {
    let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
    guard let raw = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { return nil }
    let blocks = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\r", with: "\n"
    ).components(separatedBy: "\n\n")
    func seconds(_ value: Substring) -> Double? {
      let parts = value.trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0]
        .replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
      guard (2...3).contains(parts.count) else { return nil }
      return parts.reduce(0) { $0 * 60 + $1 }
    }
    let cues: [CaptionCue] = blocks.compactMap { block in
      let lines = block.components(separatedBy: "\n")
      guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
      let times = lines[i].components(separatedBy: "-->")
      guard times.count == 2, let start = seconds(times[0][...]), let end = seconds(times[1][...]),
        end > start
      else { return nil }
      let text = lines.dropFirst(i + 1).joined(separator: "\n").replacingOccurrences(
        of: "<[^>]*>", with: "", options: .regularExpression)
      return text.isEmpty ? nil : CaptionCue(start: start, end: end, text: text)
    }
    guard let first = cues.first, let last = cues.last,
      !duration.isFinite || duration <= 0
        || (first.start < duration && last.end >= duration * 0.75
          && last.end <= duration + max(120, duration / 8))
    else { return nil }
    let language = NLLanguageRecognizer()
    for offset in [0, cues.count / 3, cues.count * 2 / 3] {
      language.processString(
        String(cues.dropFirst(offset).prefix(25).map(\.text).joined(separator: " ").prefix(850)))
    }
    return (language.languageHypotheses(withMaximum: 1)[.english] ?? 0) >= 0.75 ? cues : nil
  }
  func find(duration: Double) async throws -> [CaptionCue] {
    let missing = Failure("No matching English subtitles found.")
    let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(
        "captions-"
          + SHA256.hash(data: Data(episode.absoluteString.utf8)).map { String(format: "%02x", $0) }
          .joined())
    if let data = try? Data(contentsOf: cache), let cached = cues(data, duration: duration) {
      return cached
    }
    let series = episode.path.hasPrefix("/series/")
    guard !series || (season != nil && number != nil) else { throw missing }
    let type = series ? "series" : "movie"
    var id = imdb
    if id.isEmpty {
      let safe = CharacterSet.alphanumerics
      let name = title.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
      let url = URL(string: "https://v3-cinemeta.strem.io/catalog/\(type)/top/search=\(name).json")!
      let data = try? await fetch(url)
      let catalog = data.flatMap { try? JSONDecoder().decode(Search.self, from: $0) }
      let matches = (catalog?.metas ?? []).filter {
        $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame
          && (year.isEmpty || String(($0.releaseInfo ?? "").prefix(4)) == year)
      }
      if Set(matches.map(\.id)).count == 1 { id = matches[0].id }
    }
    let provider = URL(string: "https://subtitles.website")!
    if id.range(of: #"^tt[0-9]+$"#, options: .regularExpression) != nil {
      let key = series ? "\(id):\(season!):\(number!)" : id
      let url = provider.appendingPathComponent("stremio/subtitles/\(type)/\(key).json")
      if let data = try? await fetch(url),
        let result = try? JSONDecoder().decode(Tracks.self, from: data)
      {
        for track in result.subtitles.filter({ ["en", "eng"].contains($0.lang.lowercased()) })
          .prefix(3)
        {
          if let data = try? await fetch(track.url), let valid = cues(data, duration: duration) {
            try? data.write(to: cache, options: .atomic)
            return valid
          }
        }
      }
    }
    guard series || !year.isEmpty else { throw missing }
    var search = URLComponents(
      url: provider.appendingPathComponent("strapi/api/search/subtitles"),
      resolvingAgainstBaseURL: false)!
    let ep = series ? String(format: "S%02dE%02d", season!, number!) : ""
    search.queryItems = [
      .init(name: "format", value: "srt"), .init(name: "language", value: "en"),
      .init(name: "title", value: series ? title + " " + ep : title),
    ]
    let result = try JSONSerialization.jsonObject(with: await fetch(search.url!)) as? [String: Any]
    let candidates = (result?["data"] as? [[String: Any]] ?? []).filter { entry in
      let release = entry["release"] as? String ?? ""
      let code = (entry["language"] as? [String: Any])?["code"] as? String ?? ""
      return ["en", "eng"].contains(code.lowercased())
        && (entry["format"] as? String)?.lowercased() == "srt"
        && (entry["film_title"] as? String)?.localizedCaseInsensitiveCompare(title) == .orderedSame
        && (series ? release.localizedCaseInsensitiveContains(ep) : release.contains(year))
    }.sorted { ($0["downloads"] as? Int ?? 0) > ($1["downloads"] as? Int ?? 0) }
    for item in candidates.prefix(3) {
      guard let id = item["id"].map({ String(describing: $0) }),
        id.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
        let data = try? await fetch(
          provider.appendingPathComponent("strapi/api/search/download/" + id)),
        let link = try? JSONDecoder().decode([String: String].self, from: data)["download_url"],
        link.hasPrefix("/uploads/"), !link.contains(".."),
        let file = try? await fetch(provider.appendingPathComponent("strapi" + link)),
        let valid = cues(file, duration: duration)
      else { continue }
      try? file.write(to: cache, options: .atomic)
      return valid
    }
    throw missing
  }
}
