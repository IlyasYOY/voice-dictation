cask "voice-dictation" do
  version "0.1.1"
  sha256 "5fccd8e4654f34975ba2db6678c2c0f54793e063e8da9c40f4418a70a1828b21"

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
