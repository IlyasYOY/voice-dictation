cask "voice-dictation" do
  version "0.1.6"
  sha256 "0957a5f48b22895dceff1b81d03d35e76a933c5ba56bc6a495a1e0f3d3f6db5e"

  url "https://github.com/IlyasYOY/voice-dictation/releases/download/macos-v#{version}/Voice-Dictation-macOS-arm64.dmg"
  name "Voice Dictation"
  desc "Local and cloud voice dictation"
  homepage "https://github.com/IlyasYOY/voice-dictation"

  livecheck do
    url :homepage
    regex(/^macos-v(\d+\.\d+\.\d+)$/i)
    strategy :git
  end

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Voice Dictation.app"

  uninstall quit: "io.github.ilyasyoy.voicedictation.mac"
end
