#!/bin/bash
# Sets up this computer for Capsay. Run it once from the Capsay folder:  ./install.sh
# It asks for your password to install packages and to let Capsay read the keyboard.
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

if [ "$(id -u)" = 0 ]; then echo "Run it as yourself, not with sudo: it asks for your password when needed."; exit 1; fi

say "1. Packages Capsay uses"
if command -v apt-get >/dev/null; then
  sudo apt-get update -qq
  sudo apt-get install -y python3-gi gir1.2-atspi-2.0 at-spi2-core wl-clipboard xclip pulseaudio-utils pipewire-bin \
    speech-dispatcher espeak-ng playerctl libnotify-bin libglib2.0-bin libx11-6 libxtst6 libxext6 libvulkan1 mesa-vulkan-drivers \
    libicu-dev libfontconfig1 || true
elif command -v dnf >/dev/null; then
  sudo dnf install -y python3-gobject at-spi2-core wl-clipboard xclip pulseaudio-utils pipewire-utils speech-dispatcher espeak-ng \
    playerctl libnotify glib2 libX11 libXtst libXext vulkan-loader mesa-vulkan-drivers libicu fontconfig || true
elif command -v pacman >/dev/null; then
  sudo pacman -S --needed --noconfirm python-gobject at-spi2-core wl-clipboard xclip libpulse pipewire speech-dispatcher espeak-ng \
    playerctl libnotify glib2 libx11 libxtst libxext vulkan-icd-loader icu fontconfig || true
else
  echo "Install these yourself: PyGObject with AT-SPI, wl-clipboard, xclip, pactl, pw-record, speech-dispatcher, playerctl, notify-send."
fi

say "2. Letting Capsay read the keyboard and type"
# Capsay reads keyboards directly (so Caps Lock works on X11 and Wayland) and types through a
# virtual keyboard (uinput). Both need the 'input' group.
echo 'KERNEL=="uinput", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"' | sudo tee /etc/udev/rules.d/70-capsay.rules >/dev/null
echo uinput | sudo tee /etc/modules-load.d/capsay.conf >/dev/null
sudo modprobe uinput || true
sudo udevadm control --reload-rules && sudo udevadm trigger || true
if ! id -nG "$USER" | grep -qw input; then
  sudo usermod -aG input "$USER"
  NEED_LOGOUT=1
fi

say "3. Turning on accessibility, so Capsay can read and press apps' buttons"
gsettings set org.gnome.desktop.interface toolkit-accessibility true 2>/dev/null || true

say "4. Ollama, which runs the AI chat (skip it if you only want voice typing)"
if command -v ollama >/dev/null; then
  echo "Ollama is already installed."
else
  read -r -p "Install Ollama from ollama.com now? [y/N] " answer
  if [[ "${answer:-}" =~ ^[Yy] ]]; then curl -fsSL https://ollama.com/install.sh | sh; fi
fi

say "5. Adding Capsay to your apps"
mkdir -p "$HOME/.local/share/applications"
cat > "$HOME/.local/share/applications/capsay.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Capsay
Comment=Hold Caps Lock, talk, release
Exec="$HERE/capsay"
Icon=$HERE/capsay.png
Categories=Utility;Accessibility;
StartupNotify=false
DESKTOP
read -r -p "Start Capsay automatically when you sign in? [Y/n] " answer
if [[ ! "${answer:-}" =~ ^[Nn] ]]; then
  mkdir -p "$HOME/.config/autostart"
  cp "$HOME/.local/share/applications/capsay.desktop" "$HOME/.config/autostart/capsay.desktop"
fi

if [[ "${XDG_CURRENT_DESKTOP:-}" == *GNOME* ]] && ! gnome-extensions list 2>/dev/null | grep -q appindicator; then
  echo
  echo "GNOME shows tray icons only with the AppIndicator extension. On Ubuntu it's built in; elsewhere install"
  echo "\"AppIndicator and KStatusNotifierItem Support\" from extensions.gnome.org."
fi

say "Done."
if [ "${NEED_LOGOUT:-0}" = 1 ]; then
  echo "Log out and back in once (so the keyboard permission applies), then open Capsay from your apps."
else
  echo "Open Capsay from your apps, or run: $HERE/capsay"
fi
