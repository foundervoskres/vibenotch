# Homebrew cask for VibeNotch. Published from this repository, which doubles as a tap:
#   brew tap foundervoskres/vibenotch https://github.com/foundervoskres/vibenotch
#   brew install --cask foundervoskres/vibenotch/vibenotch   (the full name: Homebrew trusts it at once)
# `scripts/release.sh` fills in `version` and `sha256` for each release.
cask "vibenotch" do
  version "0.1.0"
  sha256 "b2c65253c0aa446c036bd7049ada6e5f0b1fe62c1874b60bc11f9c1cf6f0a3b3"

  url "https://github.com/foundervoskres/vibenotch/releases/download/v#{version}/VibeNotch-#{version}.zip"
  name "VibeNotch"
  desc "Control panel in the notch for Claude and Codex coding agents"
  homepage "https://github.com/foundervoskres/vibenotch"

  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "VibeNotch.app"

  # Before the app goes: remove VibeNotch's own hook entries from Claude's settings (other hooks are
  # left untouched; a config is put back byte for byte when nothing else changed), then quit it.
  # Entries left behind anyway (app deleted by hand) do nothing: the hook command checks for the helper.
  uninstall early_script: {
              executable:   "#{appdir}/VibeNotch.app/Contents/MacOS/VibeNotch",
              args:         ["--uninstall-hooks"],
              must_succeed: false,
            },
            quit:         "io.github.foundervoskres.VibeNotch"

  zap trash: [
    "~/Library/Application Support/VibeNotch",
    "~/Library/Preferences/io.github.foundervoskres.VibeNotch.plist",
  ]
end
