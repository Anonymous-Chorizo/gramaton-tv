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
  @State private var section: Section? = .home
  @State private var columns: NavigationSplitViewVisibility = .automatic
  @FocusState private var sidebarFocus: Section?

  @FocusState private var buttonFocused: Bool

  private var current: Section { section ?? .home }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns) {
      ScrollView {
        VStack(spacing: 2) {
          ForEach(Section.allCases, id: \.self) { item in
            let focused = sidebarFocus == item
            Button {
              section = item
              columns = .detailOnly
            } label: {
              Label(item.rawValue, systemImage: item.symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .foregroundStyle(.white)
                .background {
                  Capsule().fill(focused ? Color(red: 0.12, green: 0.32, blue: 0.65)
                    : Color.white.opacity(current == item ? 0.18 : 0))
                }
            }
            .buttonStyle(SidebarRowStyle())
            .focusEffectDisabled()
            .focused($sidebarFocus, equals: item)
            .accessibilityAddTraits(current == item ? .isSelected : [])
          }
        }
        .padding(12)
      }
      .navigationTitle("Gramaton")
    } detail: {
      NavigationStack {
        Group {
          switch current {
          case .account, .updates:
            VStack(alignment: .leading, spacing: 12) {
              sectionButton
              Group {
                if current == .account { AccountView() } else { UpdatesView() }
              }
              .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          case let item:
            Catalogue(title: item.rawValue, path: item.path) {
              sectionButton.padding(.leading, -28)
            }
          }
        }
        .toolbar(.hidden, for: .navigationBar)
        .padding(.leading, -44)
        .padding(.top, current == .account || current == .updates ? -84 : -112)
        .navigationDestination(for: Movie.self) { DetailView(movie: $0) }
        .navigationDestination(for: BrowseRoute.self) { route in
          Catalogue(title: route.title,
            path: route.url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            target: route.url) { EmptyView() }
        }
      }
      .id(current)
    }
  }

  private var sectionButton: some View {
    Button {
      columns = .all
      sidebarFocus = current
    } label: {
      HStack(spacing: 16) {
        Image(systemName: current.symbol).frame(width: 36)
        Text(current.rawValue)
      }
      .font(.headline)
      .padding(.leading, 34)
      .frame(width: 356, height: 76, alignment: .leading)
      .foregroundStyle(buttonFocused ? Color.black : .white)
      .background {
        if buttonFocused { Capsule().fill(.white) } else { Capsule().fill(.regularMaterial) }
      }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .focusEffectDisabled()
    .focused($buttonFocused)
    .accessibilityLabel("Navigation menu, " + current.rawValue)
    .accessibilityHint("Opens the sidebar")
  }
}

private struct SidebarRowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
  }
}
