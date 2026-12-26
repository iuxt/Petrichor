#!/usr/bin/env bash
set -euo pipefail

about_view="Views/Settings/AboutTabView.swift"

if rg -n 'isAcknowledgementsExpanded|acknowledgementsSection|acknowledgementItem|title: "Acknowledgements"|title: "Website"|title: "Help"|title: "License"|About\.appWiki|About\.appAcknowledgements|logo-musicbrainz|logo-tmdb|logo-wikidata|logo-lastfm' "$about_view" >/dev/null; then
    printf 'About tab still exposes legacy links.\n' >&2
    rg -n 'isAcknowledgementsExpanded|acknowledgementsSection|acknowledgementItem|title: "Acknowledgements"|title: "Website"|title: "Help"|title: "License"|About\.appWiki|About\.appAcknowledgements|logo-musicbrainz|logo-tmdb|logo-wikidata|logo-lastfm' "$about_view" >&2
    exit 1
fi

if ! rg -Fq 'URL(string: About.appWebsite)' "$about_view" ||
   ! rg -Fq 'title: "\(About.appWebsite)"' "$about_view"; then
    printf 'About must show the GitHub repository address as a link.\n' >&2
    exit 1
fi

for view in "$about_view" RabbitApp.swift; do
    if ! rg -Fq 'openWindow(id: WindowIdentifier.appUpdate)' "$view"; then
        printf '%s must open the shared software update window.\n' "$view" >&2
        exit 1
    fi
done

printf 'About tab links and update window checks passed\n'
