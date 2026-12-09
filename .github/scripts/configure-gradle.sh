#!/usr/bin/env bash
#
# Configure the Gradle user home used by `dx bundle --android` so that
# dependency resolution survives Maven Central rate limiting and transient
# network blips.
#
# - Puts Google's Maven Central mirror ahead of the default repositories.
# - Makes Gradle retry repository requests with exponential backoff.
# - Raises the HTTP timeouts used while downloading artifacts.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GRADLE_HOME="${GRADLE_USER_HOME:-$HOME/.gradle}"

mkdir -p "$GRADLE_HOME/init.d"
cp "$REPO_ROOT/.github/scripts/gradle-central-mirror.init.gradle" \
    "$GRADLE_HOME/init.d/00-central-mirror.gradle"

PROPERTIES="$GRADLE_HOME/gradle.properties"
touch "$PROPERTIES"

if ! grep -q 'org.gradle.internal.repository.max.retries' "$PROPERTIES"; then
    cat >> "$PROPERTIES" <<'EOF'
systemProp.org.gradle.internal.repository.max.retries=10
systemProp.org.gradle.internal.repository.initial.backoff=2000
systemProp.org.gradle.internal.http.connectionTimeout=60000
systemProp.org.gradle.internal.http.socketTimeout=120000
EOF
fi

echo "Configured Gradle user home: $GRADLE_HOME"
cat "$PROPERTIES"
