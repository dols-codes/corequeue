#!/bin/sh
# Installs corequeue for this user: the command in ~/.local/bin and, on a Mac,
# the menu bar app in ~/Applications. Run it again after a change. It never
# touches running jobs or your settings. uninstall.sh takes it off again.
set -eu
cd "$(dirname "$0")"
mkdir -p "$HOME/.local/bin"
# Moved into place, so a job starting now never sees half a file.
cp corequeue "$HOME/.local/bin/.corequeue.new"
chmod 755 "$HOME/.local/bin/.corequeue.new"
mv -f "$HOME/.local/bin/.corequeue.new" "$HOME/.local/bin/corequeue"
echo "Installed ~/.local/bin/corequeue"
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) echo "Your shell doesn't look there yet. Add this line to ~/.zshrc (or your shell's own file) and open a new terminal:"
     echo '  export PATH="$HOME/.local/bin:$PATH"' ;;
esac
if [ "$(uname -s)" = Darwin ]; then
  # The download from GitHub has the app; a copy of the code builds it.
  # swiftc is there without Apple's tools too, but then it only asks for them.
  if [ -d "CoreQueue.app" ]; then
    app="CoreQueue.app"
  elif xcode-select -p >/dev/null 2>&1; then
    sh build.sh
    app="build/CoreQueue.app"
  else
    echo "Skipped the menu bar app: it needs Apple's command line tools. Run xcode-select --install, then this again."
    exit 0
  fi
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/CoreQueue.app"
  cp -R "$app" "$HOME/Applications/"
  echo "Installed ~/Applications/CoreQueue.app"
fi
