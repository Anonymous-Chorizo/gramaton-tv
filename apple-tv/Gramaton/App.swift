import AVKit
import SwiftUI

enum TVSpacing {
  static let betweenButtons: CGFloat = 16
}

@main struct GramatonApp: App {
  @StateObject private var library = Library()
  var body: some Scene {
    WindowGroup { Root().environmentObject(library) }
  }
}

struct Root: View {
  @EnvironmentObject var library: Library
  @State private var checking = true
  var body: some View {
    Group {
      if checking {
        ProgressView()
      } else if library.signedIn {
        TVBrowser()
      } else {
        SignIn().buttonBorderShape(.capsule)
      }
    }.preferredColorScheme(.dark).task {
      try? await library.authenticate()
      checking = false
    }
  }
}

struct SignIn: View {
  @EnvironmentObject var library: Library
  @State private var username = ""
  @State private var password = ""
  @State private var error = ""
  @State private var busy = false
  var body: some View {
    VStack(alignment: .leading, spacing: 30) {
      HStack {
        Image("Mark").resizable().frame(width: 80, height: 80)
        Text("Gramaton").font(.largeTitle.bold())
      }
      TextField("Username or email", text: $username).textContentType(.username)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
      SecureField("Password", text: $password).textContentType(.password)
      if !error.isEmpty { Text(error).font(.caption) }
      Button(busy ? "Signing In…" : "Sign In") {
        busy = true
        error = ""
        Task {
          defer { busy = false }
          do { try await library.authenticate(username: username, password: password) } catch {
            self.error = error.localizedDescription
          }
        }
      }.disabled(busy || username.isEmpty || password.isEmpty)
    }.frame(width: 680)
  }
}

struct Artwork: View {
  let url: URL?
  var ratio: CGFloat = 2 / 3
  var body: some View {
    Rectangle().fill(.quaternary).aspectRatio(ratio, contentMode: .fit)
      .overlay {
        AsyncImage(url: url) { phase in
          if let image = phase.image {
            image.resizable().scaledToFill()
          } else {
            Image(systemName: "film").foregroundStyle(.secondary)
          }
        }
      }.clipped().accessibilityHidden(true)
  }
}
private enum EpisodePickerFocus: Hashable {
  case season
  case episode(URL)
}

struct DetailView: View {
  @EnvironmentObject var library: Library
  let movie: Movie
  @State private var episode: URL?
  @State private var details: Details?
  @State private var error = ""
  @State private var attempt = 0
  @State private var playback: PlaybackSession?
  var page: URL { episode ?? movie.id }
  var playbackPage: URL {
    guard let season = details?.season, let number = details?.number else { return page }
    var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
    parts?.queryItems = [
      .init(name: "season", value: String(season)), .init(name: "episode", value: String(number)),
    ]
    return parts?.url ?? page
  }
  var resumeKey: String { "resume." + playbackPage.absoluteString }
  @FocusState private var pickerFocus: EpisodePickerFocus?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var primaryFocus: Bool
  @State private var favorite: Bool?
  @State private var updatingFavorite = false
  @State private var actionError = ""
  @State private var showTrailer = false
  @Environment(\.openURL) private var openURL
  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 36) {
          VStack(alignment: .leading, spacing: 19) {
            Text(movie.title).font(.largeTitle.bold()).lineLimit(2)
            if !error.isEmpty {
              Text(error)
              Button("Retry") { attempt += 1 }
                .modifier(DetailActionGlass())
            } else if let details {
              let metadata = [
                details.rating.isEmpty ? "" : "★ " + details.rating,
                details.year.isEmpty ? movie.year : details.year, details.runtime,
                (details.genre.isEmpty ? movie.genre : details.genre).genreDisplayName,
              ].filter { !$0.isEmpty }.joined(separator: " · ")
              if !metadata.isEmpty { Text(metadata).font(.caption).foregroundStyle(.secondary) }
              if !details.cast.isEmpty {
                Text("Starring " + details.cast).font(.caption).foregroundStyle(.secondary).lineLimit(
                  2)
              }
              if !details.plot.isEmpty { Text(details.plot).font(.body).lineLimit(5) }
              if let season = details.season, let episode = details.number {
                Text("Season \(season) · Episode \(episode)").font(.headline)
              }
              HStack(spacing: TVSpacing.betweenButtons) {
                if !details.sources.isEmpty {
                  Button {
                    play()
                  } label: {
                    let time = UserDefaults.standard.double(forKey: resumeKey)
                    Text(
                      time > 0
                        ? "Resume at "
                          + Duration.seconds(Int(time)).formatted(.time(pattern: .hourMinuteSecond))
                        : "Play")
                  }
                  .modifier(DetailActionGlass(prominent: true))
                  .focused($primaryFocus)
                }
                if let trailer = details.trailer {
                  Button("Trailer") {
                    var parts = URLComponents(url: trailer, resolvingAgainstBaseURL: false)
                    parts?.scheme = "youtube"
                    if let app = parts?.url {
                      openURL(app) { opened in if !opened { showTrailer = true } }
                    }
                  }
                }
                Group {
                  let saved = library.watchlist.contains { $0.id.path == movie.id.path }
                  Button {
                    library.toggleSaved(movie)
                  } label: {
                    Label(
                      saved ? "Remove from Watchlist" : "Add to Watchlist",
                      systemImage: saved ? "bookmark.fill" : "bookmark"
                    )
                  }
                  if let id = details.favoriteID {
                    Button {
                      updatingFavorite = true
                      Task {
                        defer { updatingFavorite = false }
                        do {
                          if let favorite {
                            try await library.favorite(id, selected: !favorite)
                            self.favorite = !favorite
                          } else {
                            favorite = try await library.isFavorite(movie)
                          }
                        } catch { actionError = error.localizedDescription }
                      }
                    } label: {
                      Label(
                        favorite.map { $0 ? "Remove Favorite" : "Favorite" } ?? "Check Favorite",
                        systemImage: favorite == true ? "heart.fill" : "heart"
                      )
                    }
                    .disabled(updatingFavorite)
                  }
                }
                .labelStyle(.iconOnly)
              }
              .modifier(DetailActionGlass())
              .padding(.top, 12).fixedSize()
              if details.sources.isEmpty {
                Text("No playable stream available.").foregroundStyle(.secondary)
              }
            } else {
              ProgressView(movie.title)
            }
          }.frame(width: proxy.size.width * 0.50, alignment: .leading)
            .frame(maxWidth: .infinity, minHeight: details?.episodes.isEmpty == false ? 0 : proxy.size.height - 32, alignment: .bottomLeading)
            .focusSection()
          if let details, !details.episodes.isEmpty {
            EpisodePicker(
              entries: details.episodes, currentSeason: details.season, currentNumber: details.number,
              imdb: details.imdb, title: movie.title, year: details.year.isEmpty ? movie.year : details.year,
              fallbackImage: details.backdrop ?? details.poster ?? movie.poster,
              pickerFocus: $pickerFocus
            ) { item in
              if item.id != playbackPage { episode = item.id }
              else { primaryFocus = !details.sources.isEmpty }
            }
            .focusSection()
          }
        }
        .padding(.vertical, 32)
      }
    }.task(id: "\(page.absoluteString)|\(attempt)") {
      details = nil
      error = ""
      do {
        let result = try await library.details(page)
        if !Task.isCancelled { details = result }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    .background {
      Color.black.ignoresSafeArea()
      if let backdrop = details?.backdrop ?? details?.poster ?? movie.poster {
        GeometryReader { proxy in
          AsyncImage(url: backdrop) { image in
            image.resizable().scaledToFill()
          } placeholder: {
            Color.clear
          }
          .frame(width: proxy.size.width, height: proxy.size.height).clipped()
          .overlay(
            LinearGradient(
              colors: [.black.opacity(0.94), .black.opacity(0.65), .black.opacity(0.16)],
              startPoint: .leading, endPoint: .trailing))
        }
        .opacity(pickerFocus == nil ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: pickerFocus != nil)
        .ignoresSafeArea()
      }
    }
    .toolbar(.hidden, for: .tabBar)
    .task(id: details?.sources.first) {
      if details?.sources.isEmpty == false {
        await Task.yield()
        primaryFocus = true
      }
    }
    .task(id: details?.favoriteID) {
      guard details?.favoriteID != nil else { return }
      do {
        let value = try await library.isFavorite(movie)
        if !Task.isCancelled { favorite = value }
      } catch { if !Task.isCancelled { favorite = nil } }
    }
    .alert(
      "Favorites",
      isPresented: .init(get: { !actionError.isEmpty }, set: { if !$0 { actionError = "" } })
    ) {
      Button("OK") { actionError = "" }
    } message: {
      Text(actionError)
    }
    .sheet(isPresented: $showTrailer) {
      if let trailer = details?.trailer {
        VStack {
          Text("Watch trailer").font(.title)
          PhoneLink(url: trailer)
        }
      }
    }
    .fullScreenCover(item: $playback) { session in PlayerScreen(session: session) }
  }
  private func play() {
    guard let details else { return }
    let lookup = CaptionLookup(
      title: movie.title, year: details.year.isEmpty ? movie.year : details.year,
      imdb: details.imdb, episode: playbackPage, season: details.season, number: details.number)
    playback = PlaybackSession(
      sources: details.sources, title: movie.title, key: resumeKey, lookup: lookup)
  }
}

private struct DetailActionGlass: ViewModifier {
  var prominent = false

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(tvOS 26.0, *) {
      if prominent {
        content.buttonStyle(.glassProminent)
      } else {
        content.buttonStyle(.glass)
      }
    } else {
      content
    }
  }
}

private struct EpisodePicker: View {
  let entries: [Episode]
  let currentSeason: Int?
  let currentNumber: Int?
  let imdb: String
  let title: String
  let year: String
  let fallbackImage: URL?
  let pickerFocus: FocusState<EpisodePickerFocus?>.Binding
  @State private var metadata: [Int: [Int: EpisodeMetadata]] = [:]
  let choose: (Episode) -> Void
  @State private var selectedSeason: Int?

  var body: some View {
    let seasons = Set(entries.map(\.season)).sorted()
    let activeSeason = selectedSeason ?? currentSeason.flatMap { seasons.contains($0) ? $0 : nil }
      ?? seasons.first
    let episodes = entries.filter { $0.season == activeSeason }.sorted {
      $0.number.localizedStandardCompare($1.number) == .orderedAscending
    }
    let current = episodes.first {
      $0.season == currentSeason && currentNumber != nil && Int($0.number) == currentNumber
    }

    VStack(alignment: .leading, spacing: 28) {
      if let activeSeason {
        Picker("Season", selection: Binding(
          get: { activeSeason }, set: { selectedSeason = $0 }
        )) {
          ForEach(seasons, id: \.self) { Text("Season \($0)").tag($0) }
        }
        .pickerStyle(.menu)
        .focused(pickerFocus, equals: .season)
      }
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 3),
        spacing: 40
      ) {
        ForEach(episodes) { entry in
          let info = Int(entry.number).flatMap { metadata[entry.season]?[$0] }
          Button {
            choose(entry)
          } label: {
            VStack(alignment: .leading, spacing: 0) {
              Artwork(url: entry.thumbnail ?? info?.image ?? fallbackImage, ratio: 16 / 9)
              VStack(alignment: .leading, spacing: 6) {
                HStack {
                  Text("Episode \(entry.number)").font(.headline)
                  Spacer()
                  if entry.id == current?.id { Image(systemName: "checkmark") }
                }
                if !entry.title.isEmpty && entry.title.caseInsensitiveCompare("Episode \(entry.number)") != .orderedSame {
                  Text(entry.title).font(.caption).lineLimit(1)
                }
                if let summary = info?.summary {
                  Text(summary).font(.caption).lineLimit(3, reservesSpace: true)
                }
              }
              .padding(20)
            }
            .background(.regularMaterial)
          }
          .buttonBorderShape(.roundedRectangle)
          .buttonStyle(.card)
          .focused(pickerFocus, equals: .episode(entry.id))
          .accessibilityAddTraits(entry.id == current?.id ? .isSelected : [])
        }
      }
      if !metadata.isEmpty {
        Text("Episode information from TVmaze").font(.caption2).foregroundStyle(.secondary)
      }
    }
    .task(id: [imdb, title, year]) {
      metadata = [:]
      if let result = try? await episodeMetadata(imdb: imdb, title: title, year: year, seasons: Set(seasons)),
        !Task.isCancelled { metadata = result }
    }
  }
}

private struct EpisodeMetadata {
  let image: URL?
  let summary: String?
}

private func episodeMetadata(imdb: String, title: String, year: String, seasons: Set<Int>) async throws
  -> [Int: [Int: EpisodeMetadata]]
{
  struct Show: Decodable { let id: Int; let name: String; let premiered: String? }
  struct SearchResult: Decodable { let show: Show }
  struct Record: Decodable {
    struct Image: Decodable { let medium: URL? }
    let season: Int
    let number: Int?
    let image: Image?
    let summary: String?
  }

  func fetch<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
    let (data, response) = try await URLSession.shared.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return try JSONDecoder().decode(type, from: data)
  }

  let api = URL(string: "https://api.tvmaze.com")!
  let candidates: [Show]
  if !imdb.isEmpty {
    let lookup = api.appending(path: "lookup/shows").appending(queryItems: [.init(name: "imdb", value: imdb)])
    candidates = [try await fetch(lookup, as: Show.self)]
  } else {
    guard !year.isEmpty else { return [:] }
    let search = api.appending(path: "search/shows").appending(queryItems: [.init(name: "q", value: title)])
    let matches = try await fetch(search, as: [SearchResult].self).map(\.show).filter {
      $0.name.caseInsensitiveCompare(title) == .orderedSame && $0.premiered?.prefix(4) == Substring(year)
    }
    candidates = matches
  }
  var episodes: [Record] = []
  for show in candidates {
    let records = try await fetch(api.appending(path: "shows/\(show.id)/episodes"), as: [Record].self)
    if candidates.count > 1 && !seasons.subtracting([0]).isSubset(of: Set(records.map(\.season))) { continue }
    guard episodes.isEmpty else { return [:] }
    episodes = records
  }
  var metadata: [Int: [Int: EpisodeMetadata]] = [:]
  for episode in episodes {
    guard let number = episode.number else { continue }
    let summary = episode.summary.flatMap { markup -> String? in
      guard let html = try? HTML(Data(markup.utf8)) else { return nil }
      defer { xmlFreeDoc(html.document) }
      let text = html.nodes("//body//text()").map { html.value($0) }.filter { !$0.isEmpty }.joined(separator: " ")
      return text.isEmpty ? nil : text
    }
    metadata[episode.season, default: [:]][number] = EpisodeMetadata(image: episode.image?.medium, summary: summary)
  }
  return metadata
}
