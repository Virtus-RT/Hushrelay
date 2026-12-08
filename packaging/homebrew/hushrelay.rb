cask "hushrelay" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "@URL@"
  name "Hushrelay"
  desc "Local voice dictation"
  homepage "https://virtusrt.ai/hushrelay/"

  livecheck do
    url "https://virtusrt.ai/release/hushrelay/desktop/stable.json"
    strategy :json do |json|
      json.dig("release", "version")
    end
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Hushrelay.app"
  binary "#{appdir}/Hushrelay.app/Contents/MacOS/hushrelay"

  uninstall quit: "ai.virtus.hushrelay"

  zap trash: [
    "~/.config/hushrelay",
    "~/Library/Application Support/hushrelay",
    "~/Library/Caches/ai.virtus.hushrelay",
    "~/Library/HTTPStorages/ai.virtus.hushrelay",
    "~/Library/Preferences/ai.virtus.hushrelay.plist",
    "~/Library/Saved Application State/ai.virtus.hushrelay.savedState",
  ]
end
