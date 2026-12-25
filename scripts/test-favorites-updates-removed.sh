#!/usr/bin/env bash
set -euo pipefail

mode="${1:-all}"

run_favorite_checks() {
    local swift_paths=(
        Application
        Managers
        Models
        Views
        Utilities
        RabbitApp.swift
    )

    local favorite_pattern='isFavorite|toggleFavorite|trackFavoriteStatusChanged|Add to Favorites|Remove from Favorites|ToggleFavoriteIntent|FavoriteButton|loveSyncEnabled|trackLoveStatusChanged|setLoveStatus|DefaultPlaylists\.favorites|sortableIsFavorite'

    if rg -n "$favorite_pattern" "${swift_paths[@]}" \
        -g '*.swift' \
        -g '!Managers/Database/DatabaseMigration.swift' >/dev/null; then
        printf 'Favorite feature hooks remain in production Swift files.\n' >&2
        rg -n "$favorite_pattern" "${swift_paths[@]}" \
            -g '*.swift' \
            -g '!Managers/Database/DatabaseMigration.swift' >&2
        exit 1
    fi

    if rg -n '"(Add to Favorites|Remove from Favorites|Favorites|Favorite|Is Favorite|No Favorite Songs|Sync favorites as Loved tracks|Toggle Favorite for Current Track|Tracks you favorite in Rabbit will be loved on Last\.fm|Favorites or unfavorites the current track in Rabbit\.|Mark songs as favorites to see them here)"' Resources/Localizable.xcstrings >/dev/null; then
        printf 'Favorite localization keys remain.\n' >&2
        exit 1
    fi

    if rg -n 'BOOLEAN is_favorite|DefaultPlaylists\.favorites|field: "isFavorite"' README.md Views Models Managers Utilities RabbitApp.swift \
        -g '!Managers/Database/DatabaseMigration.swift' >/dev/null; then
        printf 'Favorite docs, previews, or runtime references remain.\n' >&2
        exit 1
    fi
}

run_update_checks() {
    # Sparkle may only start after an explicit Update and Restart action.
    if rg -n 'automatically(ChecksFor|Downloads)Updates\s*=\s*true|checkForUpdatesInBackground\(|SPUStandardUpdaterController|automaticUpdatesEnabled' \
        Application Managers Core Views Utilities RabbitApp.swift; then
        printf 'Unexpected automatic update check or download.\n' >&2
        exit 1
    fi

    python3 - <<'PYTHON'
import plistlib
from pathlib import Path

info = plistlib.loads(Path("Configuration/Info.plist").read_bytes())
for key in ("SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates", "SUEnableSystemProfiling"):
    assert info[key] is False, key
for key in ("SUEnableInstallerLauncherService", "SUVerifyUpdateBeforeExtraction",
            "SURequireSignedFeed", "SURequireFeedBundleIdentifier"):
    assert info[key] is True, key
PYTHON
}

run_migration_checks() {
    if rg -n 'is_favorite|idx_tracks_is_favorite' Managers/Database/DatabaseMigration.swift Managers/Database/DMSetup.swift >/dev/null; then
        printf 'Favorite schema or migration remnants remain.\n' >&2
        exit 1
    fi

    if rg -n 'Columns\.isFavorite|isFavorite' Models/Core/Track.swift Models/Core/FullTrack.swift Managers/Database/DMTrackUpdate.swift Managers/Database/DMSmartPlaylistQueries.swift Managers/Playlist/PMSmartPlaylistEvaluator.swift >/dev/null; then
        printf 'Favorite model or query references remain.\n' >&2
        exit 1
    fi
}

case "$mode" in
    favorite)
        run_favorite_checks
        ;;
    update)
        run_update_checks
        ;;
    migration)
        run_migration_checks
        ;;
    all)
        run_favorite_checks
        run_update_checks
        run_migration_checks
        ;;
    *)
        printf 'Usage: %s [favorite|update|migration|all]\n' "$0" >&2
        exit 2
        ;;
esac

printf 'Favorites removal and manual update policy checks passed (%s)\n' "$mode"
