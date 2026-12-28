# Template: scripts/release.sh fills in version and sha256 and pushes it to the-shoemaker/homebrew-tap.
cask "viebview" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/the-shoemaker/viebView/releases/download/v#{version}/viebView-#{version}.zip"
  name "viebView"
  desc "Player for the films and shows on your Plex or Jellyfin server"
  homepage "https://nsbmedia.ch/apps/viebview"

  livecheck do
    url "https://github.com/the-shoemaker/viebView"
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "viebView.app"

  uninstall quit: "ch.nsbmedia.viebview"

  zap trash: [
    "~/Library/Application Support/viebView",
    "~/Library/Caches/ch.nsbmedia.viebview",
    "~/Library/HTTPStorages/ch.nsbmedia.viebview",
    "~/Library/HTTPStorages/ch.nsbmedia.viebview.binarycookies",
    "~/Library/Preferences/ch.nsbmedia.viebview.plist",
    "~/Library/Saved Application State/ch.nsbmedia.viebview.savedState",
    "~/Library/WebKit/ch.nsbmedia.viebview",
  ]
end
