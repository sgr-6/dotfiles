-- ==================================================
--  KoolDots (2026)
--  Project URL: https://github.com/LinuxBeginnings
--  License: GNU GPLv3
--  SPDX-License-Identifier: GPL-3.0-or-later
-- ==================================================

-- Converted from:
-- - config/hypr/configs/ENVariables.conf
-- - config/hypr/UserConfigs/ENVariables.conf (active values only)

hl.env("DOTS_VERSION", "2.3.28.3")
hl.env("GDK_BACKEND", "wayland,x11,*")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("CLUTTER_BACKEND", "wayland")
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("QT_AUTO_SCREEN_SCALE_FACTOR", "1")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
hl.env("QT_QPA_PLATFORMTHEME", "qt6ct")
hl.env("QT_STYLE_OVERRIDE", "Fusion")
hl.env("QT_QUICK_CONTROLS_STYLE", "org.hyprland.style")
hl.env("GDK_SCALE", "1")
hl.env("QT_SCALE_FACTOR", "1")
hl.env("MOZ_ENABLE_WAYLAND", "1")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")

-- Kitty terminal configuration directory
local configHome = os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "") .. "/.config")
hl.env("KITTY_CONFIG_DIRECTORY", configHome .. "/hypr/UserConfigs")

-- Cursor theme defaults
hl.env("HYPRCURSOR_THEME", "Bibata-Modern-Ice")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("XCURSOR_THEME", "Bibata-Modern-Ice")
hl.env("XCURSOR_SIZE", "24")

-- NVIDIA / VM variables turned off (2026-12-24). KooL's detector enabled them
-- because an NVIDIA GPU exists, but on this laptop the Intel iGPU drives the
-- screen and the RTX 3050 should stay asleep:
--  * LIBVA_DRIVER_NAME=nvidia broke hardware video decoding (no NVIDIA VA-API
--    driver is installed), so every video was decoded on the CPU. Unset, libva
--    picks Intel's iHD driver.
--  * __GLX_VENDOR_LIBRARY_NAME=nvidia sent X11 OpenGL apps to the NVIDIA GPU.
--  * NVD_BACKEND only matters for the NVIDIA VA-API driver.
--  * GSK_RENDERER=ngl is an old name (GTK 4.22 calls it "gl"); GTK's default,
--    the same one GNOME uses, is fine on Intel.
--  * WLR_RENDERER_ALLOW_SOFTWARE is a VM-only fallback.
-- hl.env("LIBVA_DRIVER_NAME", "nvidia")
-- hl.env("__GLX_VENDOR_LIBRARY_NAME", "nvidia")
-- hl.env("NVD_BACKEND", "direct")
-- hl.env("GSK_RENDERER", "ngl")
-- hl.env("WLR_RENDERER_ALLOW_SOFTWARE", "1")

-- Fix for missing mime-info database error
local current_data_dirs = os.getenv("XDG_DATA_DIRS") or ""
if not current_data_dirs:find("/usr/share") then
  local new_data_dirs = "/usr/local/share:/usr/share"
  if current_data_dirs ~= "" then
    new_data_dirs = new_data_dirs .. ":" .. current_data_dirs
  end
  hl.env("XDG_DATA_DIRS", new_data_dirs)
end
