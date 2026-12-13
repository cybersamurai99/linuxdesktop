#!/bin/bash
set -euo pipefail
IFS=$'\n\t'

# TUI icons
ICON_ROCKET="🚀"
ICON_LIGHTNING="⚡"
ICON_REFRESH="🔄"
ICON_PACKAGE="📦"
ICON_GAME="🎮"
ICON_VIDEO="🎥"
ICON_GAME2="🕹️"
ICON_WORLD="🌍"
ICON_BRAIN="🧠"
ICON_CHECK="✅"
ICON_WARNING="⚠️"
ICON_ERROR="❌"

# Colors
NC='\033[0m'
BOLD='\033[1m'
RED='\033[31m'
GREEN='\033[32m'
YELLOW='\033[33m'
BLUE='\033[34m'
MAGENTA='\033[35m'
CYAN='\033[36m'
WHITE='\033[97m'

STATE_FILE="$HOME/.fedora_setup_stage"

cleanup() {
    local exit_code=$?
    if [[ $exit_code -ne 0 && -f "$STATE_FILE" ]]; then
        warn "\n${ICON_WARNING} Script interrupted or failed. State saved at Stage $(cat "$STATE_FILE")."
        warn "You can resume by running the script again."
    fi
    exit $exit_code
}

trap cleanup EXIT
trap 'exit 130' SIGINT
trap 'exit 143' SIGTERM

info(){ echo -e "${CYAN}${1}${NC}"; }
success(){ echo -e "${GREEN}${1}${NC}"; }
warn(){ echo -e "${YELLOW}${1}${NC}"; }
err(){ echo -e "${RED}${1}${NC}"; }

pause() {
    echo
    read -n 1 -s -r -p "$(echo -e \"${BOLD}${BLUE}Press any key to continue...${NC}\")"
    echo
}

# Path to the state file to track progress across reboots
[ ! -f "$STATE_FILE" ] && echo "1" > "$STATE_FILE"

STAGE=$(cat "$STATE_FILE")
OVERRIDE_STAGE=""

usage() {
    echo "Usage: $0 [--stage N]"
    echo
    echo "Options:"
    echo "  --stage N   Run only stage N (1-4) and do not use saved state."
    exit 1
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --stage)
                shift
                if [[ $# -eq 0 || ! "$1" =~ ^[1-4]$ ]]; then
                    err "${ICON_ERROR} Invalid stage: $1"
                    usage
                fi
                OVERRIDE_STAGE="$1"
                shift
                ;;
            -*|--*)
                err "${ICON_ERROR} Unknown option: $1"
                usage
                ;;
            *)
                err "${ICON_ERROR} Unexpected argument: $1"
                usage
                ;;
        esac
    done
}

error_exit() {
    err "${ICON_ERROR} Error occurred at Stage ${DISPATCH_STAGE:-$STAGE}. Check logs."
    exit 1
}

set_stage_and_reboot() {
    local next_stage="$1"
    echo "$next_stage" > "$STATE_FILE"
    success "${ICON_CHECK} $2"
    sudo reboot
}

stage_one() {
    info "${ICON_REFRESH} --- STAGE 1: Repository Setup and System Update ---"

    info "${ICON_LIGHTNING} Optimizing DNF5..."
    if ! grep -q "max_parallel_downloads" /etc/dnf/dnf.conf; then
        sudo sed -i 's/\[main\]/\[main\]\nmax_parallel_downloads=10/' /etc/dnf/dnf.conf
    fi

    sudo dnf5 install --refresh -y \
        https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm \
        https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm

    sudo dnf5 group upgrade core -y
    sudo dnf5 upgrade --refresh -y

    set_stage_and_reboot 2 "System updated. Rebooting to initialize new kernel..."
}

stage_two() {
    info "${ICON_PACKAGE} --- STAGE 2: Firmware and Flatpak Configuration ---"

    sudo fwupdmgr refresh --force
    local firmware_status
    if sudo fwupdmgr get-updates -y; then
        sudo fwupdmgr update -y || {
            firmware_status=$?
            [[ $firmware_status -eq 2 ]] || return "$firmware_status"
        }
    else
        firmware_status=$?
        [[ $firmware_status -eq 2 ]] || return "$firmware_status"
        info "No firmware updates available."
    fi

    flatpak remote-add --if-not-exists --system flathub https://flathub.org/repo/flathub.flatpakrepo

    set_stage_and_reboot 3 "Firmware updated. Rebooting to apply hardware changes..."
}

stage_three() {
    info "${ICON_GAME} --- STAGE 3: NVIDIA Driver Installation ---"

    warn "If Secure Boot is enabled, configure RPM Fusion's NVIDIA module signing before continuing."
    info "Installing RPM Fusion's current stable driver; its open kernel module is the default on supported GPUs."
    sudo dnf5 install --refresh -y akmod-nvidia xorg-x11-drv-nvidia-cuda
    sudo dnf5 mark user akmod-nvidia

    info "Building the NVIDIA kernel module for the running kernel..."
    sudo akmods --force --kernels "$(uname -r)"
    if ! modinfo -k "$(uname -r)" -F version nvidia >/dev/null 2>&1; then
        err "${ICON_ERROR} NVIDIA module build failed. Check 'journalctl -u akmods' before retrying."
        exit 1
    fi
    success "${ICON_CHECK} NVIDIA module is built for the running kernel."

    info "${ICON_BRAIN} Tweaking system for 4090 performance..."
    if [ ! -f /etc/sysctl.d/90-gaming.conf ] || ! grep -q "vm.max_map_count=2147483642" /etc/sysctl.d/90-gaming.conf; then
        echo "vm.max_map_count=2147483642" | sudo tee /etc/sysctl.d/90-gaming.conf
        sudo sysctl -p /etc/sysctl.d/90-gaming.conf
    fi

    set_stage_and_reboot 4 "Nvidia drivers installed and built. Rebooting to activate drivers..."
}

stage_four() {
    info "${ICON_VIDEO} --- STAGE 4: Multimedia, Apps, and Optimization ---"

    info "Configuring multimedia codecs..."
    sudo dnf5 swap -y ffmpeg-free ffmpeg --allowerasing
    sudo dnf5 install -y @multimedia --setopt=install_weak_deps=False \
        --exclude=PackageKit-gstreamer-plugin
    sudo dnf5 install -y libva-nvidia-driver
    sudo dnf5 config-manager enable fedora-cisco-openh264
    sudo dnf5 upgrade --refresh -y

    info "Installing Microsoft-compatible metric fonts..."
    sudo dnf5 install -y liberation-fonts

    info "Installing utility apps..."
    sudo dnf5 install -y fuse fuse-libs steam vlc easyeffects
    flatpak install --system -y flathub com.github.tchx84.Flatseal

    info "Installing Enpass..."
    if [ ! -f /etc/yum.repos.d/enpass-yum.repo ]; then
        sudo dnf5 config-manager addrepo --from-repofile https://yum.enpass.io/enpass-yum.repo
    fi
    sudo dnf5 install -y enpass

    info "Setting up Flatpak auto-updates..."
    sudo tee /etc/systemd/system/flatpak-update.service > /dev/null <<'EOF'
[Unit]
Description=Update Flatpak apps automatically
[Service]
Type=oneshot
ExecStart=/usr/bin/flatpak update -y --noninteractive
EOF

    sudo tee /etc/systemd/system/flatpak-update.timer > /dev/null <<'EOF'
[Unit]
Description=Run Flatpak update every 24 hours
[Timer]
OnBootSec=120
OnUnitActiveSec=24h
[Install]
WantedBy=timers.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable --now flatpak-update.timer
    sudo systemctl disable NetworkManager-wait-online.service

    info "Configuring hardware tweaks..."
    echo "options hid_apple fnmode=2" | sudo tee /etc/modprobe.d/hid_apple.conf
    echo 2 | sudo tee /sys/module/hid_apple/parameters/fnmode
    echo "Running dracut to rebuild initramfs...this will take a few seconds."
    sudo dracut --force && echo "Initramfs rebuilt successfully."

    info "Installing Development Tools..."
    # Git
    sudo dnf5 install -y git

    # VS Code
    if [ ! -f /etc/yum.repos.d/vscode.repo ]; then
        sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc
        sudo tee /etc/yum.repos.d/vscode.repo >/dev/null <<'EOF'
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
autorefresh=1
type=rpm-md
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
    fi
    sudo dnf5 install --refresh -y code

    # Docker (Repo based)
    if [ ! -f /etc/yum.repos.d/docker-ce.repo ]; then
        sudo dnf5 config-manager addrepo --from-repofile https://download.docker.com/linux/fedora/docker-ce.repo
    fi
    sudo dnf5 install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    sudo systemctl enable --now docker
    warn "Docker group membership grants root-equivalent privileges."
    sudo usermod -aG docker "$USER"

    sudo dnf5 autoremove -y
    sudo dnf5 clean all

    finalize_setup
}

finalize_setup() {
    rm "$STATE_FILE"
    echo -e "${BOLD}${GREEN}----------------------------------------------------${NC}"
    success "${ICON_CHECK} SETUP COMPLETE! Your Fedora 45 system is ready."
    echo -e "${BOLD}${GREEN}----------------------------------------------------${NC}"
}

dispatch_stage() {
    DISPATCH_STAGE="$1"
    case "$1" in
        1) stage_one ;;
        2) stage_two ;;
        3) stage_three ;;
        4) stage_four ;;
        *)
            err "${ICON_ERROR} Invalid stage: $1"
            usage
            ;;
    esac
}

main() {
    parse_args "$@"

    if [[ "$(rpm -E %fedora)" != "45" ]]; then
        err "${ICON_ERROR} This script supports Fedora 45 only."
        exit 1
    fi

    info "${ICON_ROCKET} Starting Fedora 45 Gaming Setup for RTX 4090..."
    info "This multi-stage setup reboots the system to apply updates and configure drivers."
    pause

    info "Configuring passwordless sudo for nico..."
    printf '%s\n' 'nico ALL=(ALL:ALL) NOPASSWD: ALL' | sudo visudo -cf -
    printf '%s\n' 'nico ALL=(ALL:ALL) NOPASSWD: ALL' | sudo install -o root -g root -m 0440 /dev/stdin /etc/sudoers.d/nico

    if [[ -n "$OVERRIDE_STAGE" ]]; then
        dispatch_stage "$OVERRIDE_STAGE"
    else
        dispatch_stage "$STAGE"
    fi
}

main "$@"
