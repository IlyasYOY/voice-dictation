cask "voice-dictation" do
  version "0.1.2"
  sha256 "1551de342d23012be663e911875b5a03e0144a55531e40c4a1cd422791892770"

  url "https://github.com/IlyasYOY/voice-dictation/releases/download/macos-v#{version}/Voice-Dictation-macOS-arm64.dmg"
  name "Voice Dictation"
  desc "Local and cloud voice dictation for macOS"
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
