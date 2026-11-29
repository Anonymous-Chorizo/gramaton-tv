import CoreImage.CIFilterBuiltins
import SwiftUI

struct BrowseRoute: Hashable {
  let title: String
  let url: URL
}

struct Catalogue<Header: View>: View {
  @EnvironmentObject var library: Library
  let title: String
  let path: String
  var target: URL?
  @ViewBuilder var header: () -> Header
  @State private var list: Listing?
  @State private var items: [Movie] = []
  @State private var filter = CatalogueFilter()
  @State private var draft = ""
  @State private var suggestions: [Movie] = []
  @State private var attempt = 0
  @State private var page = 1
  @State private var moreError = ""
  @State private var failure = ""
  @State private var busy = false
  @State private var moreAttempt = 0
  @State private var focusFirst = true
  @FocusState private var searchFocused: Bool
  @FocusState private var focused: Movie?
  private var isSearch: Bool { path == "search" }
  private var isHome: Bool { path.isEmpty && target == nil }
  private var url: URL { target ?? Library.origin.appendingPathComponent(isSearch ? "" : path) }
  private var revision: Int { isHome || path == "favorites" ? library.favoritesRevision : 0 }
  private struct LoadKey: Hashable {
    let filter: CatalogueFilter
    let attempt: Int
    let revision: Int
  }
  private var key: LoadKey { .init(filter: filter, attempt: attempt, revision: revision) }
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 30) {
        header()
        if isSearch {
          HStack {
            TextField("Search movies and TV shows", text: $draft)
              .focused($searchFocused)
              .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { searchFocused = true }
              }
              .submitLabel(.search).onSubmit {
                filter.query = draft.trimmingCharacters(in: .whitespacesAndNewlines)
              }
              .onChange(of: draft) { _, new in if new.isEmpty { filter.query = "" } }
              .task(id: draft) {
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled {
                  filter.query = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                }
              }

          }
        }
        if isSearch && !suggestions.isEmpty {
          Text("Suggestions").font(.headline)
          ScrollView(.horizontal) {
            LazyHStack(spacing: 30) {
              ForEach(suggestions) { movie in card(movie).frame(width: 180) }
            }.padding(16)
          }.scrollClipDisabled().focusSection()
        }
        if !isHome {
          HStack {
            if !isSearch {
              Text(title).font(.title2.bold())
              Spacer()
            }
            if isSearch {
              Picker("Type", selection: $filter.type) {
                Text("Movies & TV").tag("")
                Text("Movies").tag("movie")
                Text("TV").tag("tv")
              }
            }
            if let list, !list.sorts.isEmpty && !isSearch {
              Picker("Sort", selection: $filter.sort) {
                Text(list.sorts.first ?? "Recent").tag("")
                ForEach(Array(list.sorts.dropFirst()), id: \.self) { Text($0).tag($0) }
              }
            }
            let genres = isSearch ? searchGenres : (list?.genres ?? [])
            if !genres.isEmpty {
              Picker("Genre", selection: $filter.genre) {
                Text("All genres").tag("")
                ForEach(genres, id: \.self) { Text($0).tag($0) }
              }
            }
          }.pickerStyle(.menu)
        }
        if !failure.isEmpty {
          Text(failure)
          Button("Retry") { attempt += 1 }
        } else if isSearch && filter.query.isEmpty {
          EmptyView()
        } else if let list {
          if isHome {
            ForEach(homeShelves(list)) { shelf in
              let movies = shelf.id == "Watchlist" ? merged(shelf.items) : shelf.items
              if !movies.isEmpty {
                Text(shelf.id).font(.title2.bold())
                ScrollView(.horizontal) {
                  LazyHStack(spacing: 40) {
                    ForEach(movies) { movie in
                      card(movie, wide: shelf.id == "Featured").frame(
                        width: shelf.id == "Featured" ? 555 : 253)
                    }
                    if let more = shelf.listing {
                      NavigationLink(value: BrowseRoute(title: shelf.id, url: more)) {
                        Label("View All", systemImage: "arrow.right")
                      }
                    }
                  }.padding(18)
                }.scrollClipDisabled().focusSection()
              }
            }
          } else {
            let visible = path == "watchlist" ? merged(items) : items
            if visible.isEmpty && (list.next ?? 0) <= page {
              Text("No matching titles").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 40)], spacing: 44) {
              ForEach(visible) { movie in card(movie) }
            }
            if let next = list.next, next > page {
              if !moreError.isEmpty {
                Text(moreError)
                Button("Retry loading more") {
                  moreError = ""
                  moreAttempt += 1
                }
              } else {
                ProgressView().frame(maxWidth: .infinity)
                  .task(id: "\(next)-\(moreAttempt)") { await loadMore(next, key: key) }
              }
            }
          }
        } else {
          ProgressView(title).frame(maxWidth: .infinity)
        }
      }.padding(28)
    }
    .navigationTitle("")
    .task(id: draft) {
      suggestions = []
      guard isSearch, draft.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else {
        return
      }
      do {
        try await Task.sleep(for: .milliseconds(300))
        let result = try await library.suggestions(draft)
        try Task.checkCancellation()
        suggestions = result
      } catch {}
    }
    .task(id: key) {
      let current = key
      list = nil
      items = []
      page = 1
      moreError = ""
      failure = ""
      busy = false
      guard !isSearch || !filter.query.isEmpty else { return }
      do {
        var result = try await library.listing(url, filter: filter)
        if isSearch {
          if result.genres.isEmpty { result.genres = searchGenres }
        }
        try Task.checkCancellation()
        guard current == key else { return }
        items = result.items
        list = result
      } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
  }
  private let searchGenres = [
    "Action", "Adventure", "Animation", "Biography", "Comedy", "Crime", "Documentary", "Drama",
    "Family", "Fantasy", "History", "Horror", "Music", "Mystery", "Romance", "Science Fiction",
    "Thriller", "War", "Western",
  ]
  private func homeShelves(_ list: Listing) -> [Shelf] {
    var rows = list.shelves
    if !library.watchlist.isEmpty && !rows.contains(where: { $0.id == "Watchlist" }) {
      rows.insert(
        Shelf(id: "Watchlist", listing: Library.origin.appendingPathComponent("watchlist")),
        at: rows.first?.id == "Featured" ? 1 : 0)
    }
    return rows
  }
  private func merged(_ remote: [Movie]) -> [Movie] {
    let saved = Set(library.watchlist.map { $0.id.path })
    return library.watchlist + remote.filter { !saved.contains($0.id.path) }
  }
  private func loadMore(_ next: Int, key started: LoadKey) async {
    guard !busy, let list, next > page else { return }
    busy = true
    defer { if started == key { busy = false } }
    do {
      let extra = try await library.listing(url, filter: filter, page: next, previous: list)
      try Task.checkCancellation()
      guard started == key else { return }
      let seen = Set(items.map(\.id))
      items += extra.items.filter { !seen.contains($0.id) }
      page = next
      self.list = extra
    } catch { if !Task.isCancelled && started == key { moreError = error.localizedDescription } }
  }
  private func card(_ movie: Movie, wide: Bool = false) -> some View {
    NavigationLink(value: movie) {
      Artwork(url: movie.poster, ratio: wide ? 16 / 9 : 2 / 3)
        .overlay(alignment: .bottomLeading) {
          if wide || movie.poster == nil || focused == movie {
            LinearGradient(
              colors: [.clear, .black.opacity(0.90)], startPoint: .top, endPoint: .bottom
            )
            .frame(height: wide ? 112 : 100)
            .overlay(alignment: .bottomLeading) {
              Text(movie.title).font(.headline).foregroundStyle(.white).lineLimit(2).padding(16)
            }
          }
        }
        .overlay {
          if focused == movie {
            RoundedRectangle(cornerRadius: 15).strokeBorder(.white, lineWidth: 3)
          }
        }
        .accessibilityLabel(movie.title)
    }.buttonStyle(.card).accessibilityLabel(movie.title).accessibilityIdentifier(
      "title" + movie.id.path
    ).focused($focused, equals: movie)
      .onAppear {
        if focusFirst && !isSearch, movie.id == list?.items.first?.id {
          focusFirst = false
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focused = movie }
        }
      }
  }
}

struct PhoneLink: View {
  let url: URL
  var showAddress = true
  var body: some View {
    VStack(spacing: 24) {
      if let image {
        Image(uiImage: image).interpolation(.none).resizable().frame(width: 260, height: 260)
          .padding(20).background(.white).accessibilityLabel("QR code")
      }
      if showAddress { Text(url.absoluteString).font(.caption) }
    }
  }
  private var image: UIImage? {
    let code = CIFilter.qrCodeGenerator()
    code.message = Data(url.absoluteString.utf8)
    guard let output = code.outputImage,
      let cg = CIContext().createCGImage(output, from: output.extent)
    else { return nil }
    return UIImage(cgImage: cg)
  }
}
struct AccountView: View {
  @EnvironmentObject var library: Library
  var body: some View {
    VStack(spacing: 32) {
      Text("Manage your Gramaton account").font(.title)
      PhoneLink(url: Library.origin.appendingPathComponent("users"))
      Text("Scan with your phone to open account settings.").foregroundStyle(.secondary)
      Button("Sign Out") { library.signOut() }
    }.navigationTitle("Account")
  }
}
struct UpdatesView: View {
  var body: some View {
    VStack(spacing: 24) {
      Image("Mark").resizable().frame(width: 120, height: 120)
      Text(
        "Gramaton "
          + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
      ).font(.title)
      Text(
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
          ? "Open TestFlight on Apple TV to check for available builds."
          : "This development build receives updates when you install a new version from Xcode."
      )
      .frame(maxWidth: 880).multilineTextAlignment(.center)
    }.navigationTitle("Updates")
  }
}
