cask "hushrelay" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "@URL@"
  name "Hushrelay"
  desc "Local voice dictation"
  homepage "https://hushrelay.dev/"

  livecheck do
    url "https://dl.hushrelay.dev/release/hushrelay/desktop/stable.json"
    strategy :json do |json|
      json.dig("release", "version")
    end
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Hushrelay.app"
  binary "#{appdir}/Hushrelay.app/Contents/MacOS/hushrelay"

  uninstall quit: "dev.hushrelay.macos"

  zap trash: [
    "~/.config/hushrelay",
    "~/Library/Application Support/hushrelay",
    "~/Library/Caches/dev.hushrelay.macos",
    "~/Library/HTTPStorages/dev.hushrelay.macos",
    "~/Library/Preferences/dev.hushrelay.macos.plist",
    "~/Library/Saved Application State/dev.hushrelay.macos.savedState",
  ]
end
