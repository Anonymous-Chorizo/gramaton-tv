import SwiftUI

struct TVBrowser: View {
  private enum Section: String, CaseIterable {
    case home = "Home"
    case search = "Search"
    case movies = "Movies"
    case series = "TV"
    case watchlist = "Watchlist"
    case favorites = "Favorites"
    case updates = "Updates"
    case account = "Account"
    var symbol: String {
      switch self {
      case .home: return "house"
      case .search: return "magnifyingglass"
      case .movies: return "movieclapper"
      case .series: return "tv"
      case .watchlist: return "bookmark"
      case .favorites: return "heart"
      case .updates: return "arrow.triangle.2.circlepath"
      case .account: return "person.crop.circle"
      }
    }
    var path: String { self == .home ? "" : self == .series ? "series" : rawValue.lowercased() }
  }

  var body: some View {
    if #available(tvOS 18.0, *) {
      TabView {
        ForEach(Section.allCases, id: \.self) { item in
          Tab(item.rawValue, systemImage: item.symbol) { destination(item) }
        }
      }
      .tabViewStyle(.sidebarAdaptable)
    } else {
      TabView {
        ForEach(Section.allCases, id: \.self) { item in
          destination(item).tabItem { Label(item.rawValue, systemImage: item.symbol) }
        }
      }
    }
  }

  private func destination(_ item: Section) -> some View {
    NavigationStack {
      Group {
        switch item {
        case .account: AccountView()
        case .updates: UpdatesView()
        default: Catalogue(title: item.rawValue, path: item.path)
        }
      }
      .buttonBorderShape(.capsule)
      .navigationDestination(for: Movie.self) { DetailView(movie: $0).buttonBorderShape(.capsule) }
      .navigationDestination(for: BrowseRoute.self) { route in
        Catalogue(
          title: route.title,
          path: route.url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
          target: route.url)
          .buttonBorderShape(.capsule)
      }
    }
  }
}
