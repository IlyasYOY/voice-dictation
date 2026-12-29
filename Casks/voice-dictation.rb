cask "voice-dictation" do
  version "0.1.5"
  sha256 "e8ec4502bd095231ffc78b3aaa7fc7f87a4eb956ab10a0a1ce413e1ab24f0e1e"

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
