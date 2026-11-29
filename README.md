# Gramaton TV

Gramaton has two native clients. Both use the Gramaton account and catalogue. Each stores its watchlist additions and playback checkpoints on the device.

| Platform | Source | Build entry point |
| --- | --- | --- |
| Fire TV and Android TV | [Android app](app/) · Java and Media3 | Gradle wrapper at the repository root |
| Apple TV | [tvOS app](apple-tv/Gramaton/) · SwiftUI and AVKit | [GramatonTV.xcodeproj](apple-tv/GramatonTV.xcodeproj/) |

## Fire TV and Android TV

From the repository root, run `./gradlew :app:assembleDebug`. Add `-PfireTv` for the Fire TV launcher artwork and update channel. The [Fire TV guide](FIRE_TV.md) covers SDK setup, remote navigation, testing, and APK distribution.

## Apple TV

Open the checked-in Xcode project and select the **GramatonTV** scheme and an Apple TV simulator. Press **Run**. The deployment target is tvOS 17 or later.

For a private install on hardware, pair the Apple TV with Xcode, select your development team under **Signing & Capabilities**, choose the paired TV as the destination, and run. Sign in to Gramaton on the TV. Use the same team and bundle identifier for subsequent updates.

The [XcodeGen specification](apple-tv/project.yml) defines the project. After changing target settings or adding source files, run `xcodegen generate` from `apple-tv/` and commit the updated project alongside the changes.
