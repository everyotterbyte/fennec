#!/usr/bin/env bash
# The init container (compose.yaml). Never prints a secret, except `key`, which prints the new API key
# once, to the terminal that asked for it.
#   secrets  makes the store's secrets and the S3 key once, in the secrets volume
#   deploy   sets up the store's key and bucket, then deploys our Convex functions and settings, only
#            when they changed since the last deploy
#   key      creates the single user if needed and gives it a new API key (the old one stops working)
#   limit N  sets the user's monthly spending limit, in cents
#   run ...  any `npx convex run` call, for maintenance and tests (e.g. deletion:sweep with asOf)
set -euo pipefail
cd /app
S=/secrets

admin_key() {
  local creds=/convex/data/credentials
  /convex/generate_key "$(cat $creds/instance_name)" "$(cat $creds/instance_secret)" 2>/dev/null
}

convex_env() {
  export CONVEX_SELF_HOSTED_URL=http://backend:3210
  CONVEX_SELF_HOSTED_ADMIN_KEY=$(admin_key)
  export CONVEX_SELF_HOSTED_ADMIN_KEY
}

wait_for() { # url
  for _ in $(seq 1 120); do curl -sf -o /dev/null "$1" && return 0; sleep 1; done
  echo "init: $1 did not answer" >&2
  exit 1
}

# The trainer on Modal (if a token was added) must be the one this server ships: deploy it again if not.
ensure_trainer() {
  wait_for_deployer
  npx convex run settings:ensureDeployed '{}' 2>/dev/null | tr -d '"' | sed 's/^/init: /' || echo "init: could not check the deployed trainer; it is checked on the next start" >&2
}

# The newest server release, for the page's update check (convex/updates.ts); every 6 hours after.
check_updates() {
  npx convex run updates:check '{}' 2>/dev/null | tr -d '"' | sed 's/^/init: /' || echo "init: could not check for updates; it is checked again within 6 hours" >&2
}

wait_for_deployer() {
  for _ in $(seq 1 60); do curl -s -o /dev/null http://deployer:8000/version && return 0; sleep 1; done
}

garage() { # method path [body]
  curl -sf -X "$1" -H "Authorization: Bearer $(cat $S/garage-admin)" "http://store:3903/v2/$2" ${3:+-d "$3"}
}

case "${1:-}" in
secrets)
  umask 077
  [ -s $S/garage-rpc ] || openssl rand -hex 32 > $S/garage-rpc
  [ -s $S/garage-admin ] || openssl rand -base64 32 > $S/garage-admin
  [ -s $S/s3-key-id ] || echo "GK$(openssl rand -hex 12)" > $S/s3-key-id
  [ -s $S/s3-secret ] || openssl rand -hex 32 > $S/s3-secret
  [ -s $S/deployer ] || openssl rand -hex 32 > $S/deployer
  ;;

deploy)
  wait_for http://store:3903/health
  wait_for http://backend:3210/version
  kid=$(cat $S/s3-key-id)
  if ! garage GET "GetKeyInfo?id=$kid" > /dev/null; then
    garage POST ImportKey "{\"accessKeyId\":\"$kid\",\"secretAccessKey\":\"$(cat $S/s3-secret)\",\"name\":\"fennec-server\"}" > /dev/null
  fi
  bucket=$(garage GET "GetBucketInfo?globalAlias=audio" || garage POST CreateBucket '{"globalAlias":"audio"}')
  bucket_id=$(node -e 'console.log(JSON.parse(process.argv[1]).id)' "$bucket")
  garage POST AllowBucketKey "{\"bucketId\":\"$bucket_id\",\"accessKeyId\":\"$kid\",\"permissions\":{\"read\":true,\"write\":true,\"owner\":false}}" > /dev/null

  convex_env
  # Settings the functions read. TRAINER_URL and TRAINER_SECRET come from fennec-server/.env.
  settings=(
    "S3_ENDPOINT=http://store:3900"
    "S3_PUBLIC_ENDPOINT=$PUBLIC_STORE_URL"
    "S3_BUCKET=audio"
    "S3_REGION=garage"
    "S3_ACCESS_KEY_ID=$kid"
    "S3_SECRET_ACCESS_KEY=$(cat $S/s3-secret)"
    "WEB_URL=$PUBLIC_WEB_URL"
    "TRAINER_URL=${TRAINER_URL:-}"
    "TRAINER_SECRET=${TRAINER_SECRET:-}"
    "DEPLOYER_URL=http://deployer:8000"
    "DEPLOYER_SECRET=$(cat $S/deployer)"
    "SERVER_VERSION=$FENNEC_SERVER_VERSION"
  )
  fingerprint=$( (find convex package-lock.json -type f -not -path 'convex/_generated/*' | sort | xargs cat; printf '%s\n' "${settings[@]}") | sha256sum | cut -c1-64)
  if [ "$(npx convex env get DEPLOYED_FINGERPRINT 2>/dev/null || true)" = "$fingerprint" ]; then
    echo "init: functions and settings unchanged; nothing to deploy"
    ensure_trainer
    check_updates
    exit 0
  fi
  for kv in "${settings[@]}"; do
    name=${kv%%=*}
    value=${kv#*=}
    if [ -n "$value" ]; then
      npx convex env set "$name" "$value" > /dev/null
    else
      npx convex env remove "$name" > /dev/null 2>&1 || true
    fi
  done
  npx convex deploy -y --typecheck disable --codegen disable
  npx convex env set DEPLOYED_FINGERPRINT "$fingerprint" > /dev/null
  echo "init: deployed"
  ensure_trainer
  check_updates
  ;;

key)
  convex_env
  key="fk_$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')"
  hash=$(printf %s "$key" | sha256sum | cut -c1-64)
  npx convex run auth:setKey "{\"hash\":\"$hash\",\"ending\":\"${key: -4}\"}" > /dev/null
  echo "Your Fennec server key (shown once; enter it in Fennec with the URL http://127.0.0.1:3211):"
  echo "$key"
  ;;

limit)
  convex_env
  npx convex run auth:setMonthlyLimit "{\"cents\":${2:?cents}}"
  ;;

run)
  convex_env
  shift
  npx convex run "$@"
  ;;

*)
  echo "usage: init.sh secrets | deploy | key | limit <cents> | run <function> [args]" >&2
  exit 2
  ;;
esac
