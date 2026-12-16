#!/bin/sh
# Writes the Homebrew cask for a release: dist/signet-wallet.rb.
#
#   scripts/cask.sh <version> [zip]
#
# The zip defaults to dist/Signet-<version>.zip and must be the very file attached to the GitHub
# release, since the cask pins its SHA-256. scripts/release.sh runs this after the final
# (stapled) zip is made; the release workflow attaches the cask to the release and then commits
# it to the tap as Casks/signet-wallet.rb.
#
# The token is signet-wallet because homebrew-cask already has a "signet" (Eclectic Light's
# signature checker), whose app is also called Signet.app; hence conflicts_with.
#
# zap never names ~/.signet or ~/.signet_backups: they hold the user's keys.
set -eu

cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/cask.sh <version> [zip]}"
ZIP="${2:-dist/Signet-$VERSION.zip}"
CASK="dist/signet-wallet.rb"

[ -s "$ZIP" ] || { echo "No $ZIP"; exit 1; }
SHA256="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"

mkdir -p dist
cat > "$CASK" <<CASK
cask "signet-wallet" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/drchrispinnock/signet/releases/download/v#{version}/Signet-#{version}.zip"
  name "Signet"
  desc "Tezos wallet"
  homepage "https://signetwallet.org/"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  conflicts_with cask: "signet"
  depends_on macos: :sequoia

  app "Signet.app"

  zap trash: [
    "~/Library/Application Scripts/org.tezos.signet",
    "~/Library/Caches/org.tezos.signet",
    "~/Library/Caches/Signet",
    "~/Library/HTTPStorages/org.tezos.signet",
    "~/Library/HTTPStorages/org.tezos.signet.binarycookies",
    "~/Library/Logs/Signet",
    "~/Library/Preferences/org.tezos.signet.plist",
    "~/Library/Saved Application State/org.tezos.signet.savedState",
    "~/Library/WebKit/org.tezos.signet",
  ]

  caveats <<~EOS
    Your accounts and keys are in ~/.signet, with backups in ~/.signet_backups.
    Uninstalling Signet, even with --zap, leaves both in place.
  EOS
end
CASK
echo "==> $CASK"
