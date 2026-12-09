#!/usr/bin/env bash
set -euo pipefail

atlas="$1/bin/atlas"
atlas_run="$1/bin/atlas-run"
version="$2"
runtime_path="$3"

"$atlas" --version | grep -F "version: $version "
"$atlas_run" --version | grep -F "version: $version "

export HOME="$PWD/home"
origin="$PWD/remotes/sample"
consumer="$PWD/consumer"
mkdir -p "$HOME" "$origin" "$consumer/deps/.cache"
printf 'version = "1.0.0"\n' > "$origin/sample.nimble"
git -C "$origin" init -q -b main
git -C "$origin" add sample.nimble
git -C "$origin" -c user.name='Atlas Test' -c user.email=atlas@example.invalid \
  commit -qm 'Add sample package'
git -C "$origin" tag v1.0.0

printf '{"deps":"deps"}\n' > "$consumer/atlas.config"
printf '[]\n' > "$consumer/deps/.cache/packages.json"
cat > "$consumer/consumer.nimble" <<'EOF'
version = "1.0.0"
requires "https://example.invalid/review/sample >= 1.0.0"
EOF

export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="url.file://$PWD/remotes/.insteadOf"
export GIT_CONFIG_VALUE_0="https://example.invalid/review/"
cd "$consumer"
PATH="$runtime_path" "$atlas" install --noexec
test -f deps/sample/sample.nimble
