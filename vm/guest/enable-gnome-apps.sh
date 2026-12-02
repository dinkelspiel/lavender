#!/usr/bin/env bash
# GNOME app stack for lavender: Nautilus (folders, "Show in folder"), the GNOME GTK4/libadwaita file chooser via
# xdg-desktop-portal-gnome, and the GNOME default apps. Idempotent; runs as root (vm/ssh.sh 'sudo bash …').
set -e
pacman -S --noconfirm --needed \
    nautilus xdg-desktop-portal xdg-desktop-portal-gnome xdg-desktop-portal-gtk xdg-desktop-portal-wlr \
    loupe papers file-roller showtime decibels gnome-text-editor gvfs dconf >/dev/null
echo "gnome apps: $(pacman -Q nautilus xdg-desktop-portal-gnome loupe papers | tr '\n' ' ')"
