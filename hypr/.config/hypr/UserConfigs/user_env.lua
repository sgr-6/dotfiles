-- ==================================================
--  KoolDots (2026)
--  Project URL: https://github.com/LinuxBeginnings
--  License: GNU GPLv3
--  SPDX-License-Identifier: GPL-3.0-or-later
-- ==================================================
-- User environment overrides template.
-- Keep this file for personal env additions that should survive updates.

-- Examples:
-- hl.env("QT_QPA_PLATFORMTHEME", "qt6ct")
-- hl.env("GDK_SCALE", "1")
-- hl.env("QT_SCALE_FACTOR", "1")
hl.env("WEATHER_UNITS", "metric")

-- Cursor size: Settings > accessibility > cursor size rewrites these two lines
-- (and GNOME's cursor-size, which GTK apps read, so both desktops match).
hl.env("XCURSOR_SIZE", "24") -- settings: cursor size
hl.env("HYPRCURSOR_SIZE", "24") -- settings: cursor size
