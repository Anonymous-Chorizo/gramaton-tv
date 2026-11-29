import AVKit
import SwiftUI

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
        SignIn()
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
  @FocusState private var primaryFocus: Bool
  @State private var favorite: Bool?
  @State private var updatingFavorite = false
  @State private var actionError = ""
  @State private var showTrailer = false
  @State private var chooseEpisodes = false
  @Environment(\.openURL) private var openURL
  var body: some View {
    GeometryReader { proxy in
      ScrollView {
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
              details.genre.isEmpty ? movie.genre : details.genre,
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
            HStack(spacing: 8) {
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
              if !details.episodes.isEmpty { Button("Episodes") { chooseEpisodes = true } }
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
              .buttonBorderShape(.circle)
            }
            .modifier(DetailActionGlass())
            .buttonBorderShape(.capsule)
            .padding(.top, 12).fixedSize()
            if details.sources.isEmpty {
              Text("No playable stream available.").foregroundStyle(.secondary)
            }
          } else {
            ProgressView(movie.title)
          }
        }.frame(width: proxy.size.width * 0.50, alignment: .leading)
          .frame(maxWidth: .infinity, minHeight: proxy.size.height - 32, alignment: .bottomLeading)
          .padding(.bottom, 32)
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
        }.ignoresSafeArea()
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
    .sheet(isPresented: $chooseEpisodes) {
      if let details {
        EpisodePicker(entries: details.episodes, initial: details.season ?? 1) { item in
          chooseEpisodes = false
          episode = item.id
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

struct EpisodePicker: View {
  let entries: [Episode]
  @State var initial: Int
  let choose: (Episode) -> Void
  private func season(_ entry: Episode) -> Int {
    URLComponents(url: entry.id, resolvingAgainstBaseURL: false)?.queryItems?.first {
      $0.name == "season"
    }?.value.flatMap(Int.init) ?? 1
  }
  var body: some View {
    VStack(spacing: 28) {
      Picker("Season", selection: $initial) {
        ForEach(Set(entries.map(season)).sorted(), id: \.self) { Text("Season \($0)").tag($0) }
      }.pickerStyle(.menu)
      List(entries.filter { season($0) == initial }) { entry in
        Button(entry.label) { choose(entry) }
      }
    }.padding(50)
  }
}
