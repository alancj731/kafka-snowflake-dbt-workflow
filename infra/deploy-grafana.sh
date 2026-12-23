#!/usr/bin/env bash
# Connects Grafana to Snowflake and uploads the dashboards and alerts in grafana/. Safe to run again: it replaces
# them, so changes that you made only in Grafana are lost. Alerts are emailed to ALERT_EMAIL, if .env has one.
# Grafana Cloud's free plan only sends email to members of your Grafana account.
#
# Before the first run: run secrets/snowflake-setup-grafana.sql in Snowflake, install the Snowflake plugin in Grafana,
# and save a service account token with the Admin role as secrets/grafana_token.
#
#   infra/deploy-grafana.sh
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

FOLDER=ecommerce
SOURCE=snowflake-ecommerce

api() {   # method, path; the JSON body comes from stdin. The token goes through a file handle, so that `ps` can't show it.
  local answer
  answer=$(curl -sS --fail-with-body -m 60 -X "$1" "$GRAFANA_URL$2" -H 'Content-Type: application/json' \
    -H 'X-Disable-Provenance: true' --data-binary @- \
    -K <(printf 'header = "Authorization: Bearer %s"' "$(tr -d '[:space:]' < secrets/grafana_token)")) ||
    { echo "Grafana refused $1 $2: $answer" >&2; return 1; }
  printf '%s\n' "$answer"
}
exists() { api GET "$1" < /dev/null > /dev/null 2>&1; }

echo "Snowflake connection"
source_json() {
  jq -n --arg uid "$SOURCE" --arg account "$SNOWFLAKE_ACCOUNT" --rawfile key secrets/snowflake_grafana_key.p8 '{
    uid: $uid, name: "Snowflake (E-commerce)", type: "grafana-snowflake-datasource", access: "proxy",
    jsonData: {account: $account, username: "GRAFANA_USER", role: "GRAFANA_ROLE", warehouse: "ECOMMERCE_WH",
               database: "ECOMMERCE_DW", schema: "MARTS", authType: "keypair", timeInterval: "1m"},
    secureJsonData: {privateKey: $key}}'
}
if [[ ! -s secrets/snowflake_grafana_key.p8 ]]; then
  echo "  No key in secrets/, so the existing connection stays as it is"   # GitHub Actions doesn't have the key
elif exists "/api/datasources/uid/$SOURCE"; then
  source_json | api PUT "/api/datasources/uid/$SOURCE" > /dev/null
else
  source_json | api POST /api/datasources > /dev/null
fi
api GET "/api/datasources/uid/$SOURCE/health" < /dev/null | jq -r '"  " + .message'

exists "/api/folders/$FOLDER" ||
  jq -n --arg uid "$FOLDER" '{uid: $uid, title: "E-commerce"}' | api POST /api/folders > /dev/null

echo "Dashboards"
for file in grafana/dashboards/*.json; do
  jq --arg folder "$FOLDER" '{dashboard: ., folderUid: $folder, overwrite: true}' "$file" |
    api POST /api/dashboards/db | jq -r --arg url "$GRAFANA_URL" '"  " + $url + .url'
done

echo "Alerts"
RECEIVER=ecommerce-email
if [[ -n "${ALERT_EMAIL:-}" ]]; then
  contact=$(jq -n --arg uid "$RECEIVER" --arg to "$ALERT_EMAIL" \
    '{uid: $uid, name: $uid, type: "email", settings: {addresses: $to, singleEmail: true}}')
  if api GET /api/v1/provisioning/contact-points < /dev/null | jq -e --arg uid "$RECEIVER" 'any(.uid == $uid)' > /dev/null; then
    api PUT "/api/v1/provisioning/contact-points/$RECEIVER" <<< "$contact" > /dev/null
  else
    api POST /api/v1/provisioning/contact-points <<< "$contact" > /dev/null
  fi
fi
for file in grafana/alerts/*.json; do
  # One email per problem, and a reminder every 12 hours while it lasts.
  jq --arg receiver "${ALERT_EMAIL:+$RECEIVER}" 'if $receiver == "" then . else
      .rules[].notification_settings = {receiver: $receiver, group_by: ["grafana_folder", "alertname"], repeat_interval: "12h"} end' "$file" |
    api PUT "/api/v1/provisioning/folder/$FOLDER/rule-groups/$(basename "$file" .json)" | jq -r '.rules[] | "  " + .title'
done
