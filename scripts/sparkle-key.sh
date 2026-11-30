#!/bin/zsh
# One time: makes the Sparkle key that signs Glide updates, stores it in Google Secret Manager (ghenti project,
# secret glide-sparkle-ed-key), deletes it from the login keychain, and prints the public key for SUPublicEDKey in
# project.yml. Losing the key means installed copies can't take updates.
# Run after a build has fetched Sparkle (build/dd/SourcePackages).
set -euo pipefail
cd "${0:A:h}/.."
bin=build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin
account=glide-release secret=glide-sparkle-ed-key project=ghenti

if gcloud secrets describe $secret --project $project >/dev/null 2>&1; then
  echo "$secret already exists in Secret Manager; not replacing it." >&2; exit 1
fi
"$bin/generate_keys" --account $account >/dev/null
public=$("$bin/generate_keys" --account $account -p)
key() { security find-generic-password -s https://sparkle-project.org -a $account -w | tr -d '\n'; }

gcloud secrets create $secret --project $project --replication-policy=automatic --quiet >/dev/null
key | gcloud secrets versions add $secret --project $project --data-file=- --quiet >/dev/null
# Only drop the keychain copy once Secret Manager gives back the same key.
[[ "$(gcloud secrets versions access latest --secret $secret --project $project)" == "$(key)" ]]
security delete-generic-password -s https://sparkle-project.org -a $account >/dev/null
echo "Stored in Secret Manager as $secret. SUPublicEDKey: $public"
