# Homebrew cask for VibeNotch. Published from this repository, which doubles as a tap:
#   brew tap foundervoskres/vibenotch https://github.com/foundervoskres/vibenotch
#   brew install --cask foundervoskres/vibenotch/vibenotch   (the full name: Homebrew trusts it at once)
# `scripts/release.sh` fills in `version` and `sha256` for each release.
cask "vibenotch" do
  version "0.3.6"
  sha256 "3e015b5ef6111681d3815a543401d1b0e273a3f6e11a44f07e8e9c17c085a6d4"

  url "https://github.com/foundervoskres/vibenotch/releases/download/v#{version}/VibeNotch-#{version}.zip"
  name "VibeNotch"
  desc "Mini dashboard in the notch for Claude, Codex and DeepSeek chats"
  homepage "https://github.com/foundervoskres/vibenotch"

  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "VibeNotch.app"

  # Notarized, but Homebrew quarantines what it installs, and an update nobody opens by hand stays so: macOS
  # then checks it at the next login, before it can, and refuses to open it. Installed, it is no longer quarantined.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/VibeNotch.app"]
  end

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
