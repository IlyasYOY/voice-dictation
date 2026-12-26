cask "voice-dictation" do
  version "0.1.4"
  sha256 "2f6aa1456704789a7f6a4335ef5d1c8f63443b8ae45c4a3802a45081a56b5711"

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
