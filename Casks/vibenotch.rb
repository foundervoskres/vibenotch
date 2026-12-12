# Homebrew cask for VibeNotch. Published from this repository, which doubles as a tap:
#   brew tap foundervoskres/vibenotch https://github.com/foundervoskres/vibenotch
#   brew install --cask foundervoskres/vibenotch/vibenotch   (the full name: Homebrew trusts it at once)
# `scripts/release.sh` fills in `version` and `sha256` for each release.
cask "vibenotch" do
  version "0.1.7"
  sha256 "a71d5d69a9cd10a871a8a8eb8f756a76546b8f6310cc244e3a7b36b40369e172"

  url "https://github.com/foundervoskres/vibenotch/releases/download/v#{version}/VibeNotch-#{version}.zip"
  name "VibeNotch"
  desc "Control panel in the notch for Claude and Codex coding agents"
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
