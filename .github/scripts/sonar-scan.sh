#!/usr/bin/env bash
set -euo pipefail

: "${SONAR_TOKEN:?SONAR_TOKEN is required}"
: "${GITHUB_TOKEN:?GITHUB_TOKEN is required}"
: "${SONAR_PROJECT_KEY:?SONAR_PROJECT_KEY is required}"
: "${TEST_PROJECTS:?TEST_PROJECTS is required}"
: "${USE_DEFRA_NUGET:?USE_DEFRA_NUGET is required}"

./.sonar/scanner/dotnet-sonarscanner begin \
  /k:"$SONAR_PROJECT_KEY" \
  /o:"defra" \
  /d:sonar.token="$SONAR_TOKEN" \
  /d:sonar.host.url="https://sonarcloud.io" \
  /d:sonar.cs.vscoveragexml.reportsPaths="coverage*.xml"

if [[ "${USE_DEFRA_NUGET:-true}" == "true" ]]; then
  dotnet nuget remove source defra
  dotnet nuget add source \
    --username USERNAME \
    --password "$GITHUB_TOKEN" \
    --store-password-in-clear-text \
    --name defra \
    "https://nuget.pkg.github.com/${GITHUB_REPOSITORY_OWNER}/index.json"
fi

dotnet build --no-incremental

for project in $TEST_PROJECTS; do
  ./.sonar/coverage/dotnet-coverage collect "dotnet test tests/$project" \
    -f xml -o "coverage.$project.xml"
done

./.sonar/scanner/dotnet-sonarscanner end /d:sonar.token="$SONAR_TOKEN"