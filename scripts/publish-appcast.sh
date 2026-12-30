#!/bin/sh
# publish-appcast.sh — publish the generated appcast.xml to the gh-pages
# branch. GitHub Pages hosts the Sparkle feed at a stable URL:
#   https://atremar.github.io/pt7ms-log-bridge/appcast.xml
#
# The branch carries ONLY the feed and a small index — main's content
# (design doc, backlog, reviews) is never published. The first run
# creates the branch from an empty tree; later runs append a commit and
# push. Run after scripts/release.sh (full release path).
#
# Usage: publish-appcast.sh build/dist/appcast.xml
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

die() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

[ "$#" -eq 1 ] || die "usage: publish-appcast.sh <appcast.xml>"
appcast="$1"
[ -f "$appcast" ] || die "appcast not found: $appcast"

worktree=".worktrees/gh-pages"
rm -rf "$worktree"

if ! git show-ref --verify --quiet refs/heads/gh-pages; then
    echo "== creating gh-pages branch (empty tree) =="
    empty_tree=$(git hash-object -w -t tree /dev/null)
    commit=$(git commit-tree "$empty_tree" -m "gh-pages: initial branch")
    git branch gh-pages "$commit"
fi

git worktree add "$worktree" gh-pages
trap 'git worktree remove --force "$worktree" 2>/dev/null || true' EXIT

cp "$appcast" "$worktree/appcast.xml"
if [ ! -f "$worktree/index.html" ]; then
    cat > "$worktree/index.html" <<'EOF'
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>PT7MS Bridge — updates</title></head>
<body>
<h1>PT7MS Bridge</h1>
<p>This site hosts the Sparkle update feed: <a href="appcast.xml">appcast.xml</a>.
Get the app from the <a href="https://github.com/atremar/pt7ms-log-bridge/releases">GitHub releases</a>.</p>
</body>
</html>
EOF
fi
git -C "$worktree" add appcast.xml index.html
git -C "$worktree" commit -m "appcast: publish feed"
git -C "$worktree" push origin gh-pages
echo "appcast published to gh-pages."
