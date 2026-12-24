#!/usr/bin/env bash
# MCP サーバー（Cloud Run）の前に WAF（Cloud Armor）を置くための手順。
#
# いまの構成: terass.house（Firebase Hosting）が /mcp/home-buying・/ai/home-buying・/go/home-buying を
# Cloud Run に転送している。Firebase Hosting には Cloud Armor を付けられないため、外部アプリケーション
# ロードバランサ（LB）を terass.house の前に置き、上の3つのパスだけ Cloud Run に、それ以外は今までどおり
# Firebase Hosting に流す。公開している URL は変わらない。
#
# 既定は「表示だけ」。実行するコマンドを並べるだけで、何も作らない。
#   bash scripts/hbf_mcp/waf.sh            # 全部の手順を表示
#   bash scripts/hbf_mcp/waf.sh policy     # Cloud Armor のルールだけ表示
#   APPLY=1 bash scripts/hbf_mcp/waf.sh policy   # 実際に作る（課金が発生する。オーナーが実行する）
#
# DNS の切り替えと Cloud Run の受け口（ingress）の締め付けは、このスクリプトでは行わない（README の手順を参照）。
set -euo pipefail
PROJECT="${PROJECT:-terass-house}"
REGION="${REGION:-asia-northeast1}"
SERVICE="${SERVICE:-home-buying-framework-mcp}"
DOMAIN="${DOMAIN:-terass.house}"
FIREBASE_ORIGIN="${FIREBASE_ORIGIN:-terass-house.web.app}"   # 3つのパス以外の転送先
POLICY="${POLICY:-hbf-mcp-waf}"
PREFIX="${PREFIX:-hbf}"   # LB まわりの資源名の頭
# 接続元 IP ごとの上限。アプリ側（HBF_RATE_PER_MIN=60）より緩くし、アプリの 429 より先に締め出さない。
# 超えたら BAN_SEC 秒のあいだ 429 を返す。
RATE_COUNT="${RATE_COUNT:-300}"
BAN_SEC="${BAN_SEC:-600}"
APPLY="${APPLY:-0}"
STEP="${1:-all}"

run() {
  printf '%q ' "$@"; echo
  if [[ "$APPLY" == "1" ]]; then "$@"; fi
}
g() { run gcloud "$@" --project "$PROJECT"; }

policy() {
  echo "# 1) Cloud Armor のポリシーとルール（Standard。ポリシー1つ＋ルール数に応じた月額と、リクエスト数の従量）"
  g compute security-policies create "$POLICY" --description "home-buying-framework MCP WAF"
  # 誤検知の少ないもの（スキャナ・プロトコル攻撃・パス探索・コマンド実行）は最初から止める。
  # 感度 1 は誤検知が少ない設定。相談の本文（日本語の JSON）に当たりやすい SQLi・XSS は、まずプレビュー
  # （止めずにログだけ残す）で入れ、2週間ほどログを見てから --no-preview で有効にする。
  local prio=1000 rule
  for rule in scannerdetection-v33-stable protocolattack-v33-stable lfi-v33-stable rce-v33-stable; do
    g compute security-policies rules create "$prio" --security-policy "$POLICY" \
      --expression "evaluatePreconfiguredWaf('${rule}', {'sensitivity': 1})" --action deny-403
    prio=$((prio + 10))
  done
  for rule in sqli-v33-stable xss-v33-stable; do
    g compute security-policies rules create "$prio" --security-policy "$POLICY" \
      --expression "evaluatePreconfiguredWaf('${rule}', {'sensitivity': 1})" --action deny-403 --preview
    prio=$((prio + 10))
  done
  # 公開している3つのパス以外は Cloud Run に届かせない（LB の振り分けの外側でも念のため止める）
  g compute security-policies rules create 1500 --security-policy "$POLICY" \
    --expression "!request.path.matches('^/(mcp|ai|go)/home-buying(/.*)?$')" --action deny-404
  # 接続元 IP ごとの回数制限（Cloud Armor は LB が見た本当の接続元で数えるので、X-Forwarded-For の偽装が効かない）
  g compute security-policies rules create 2000 --security-policy "$POLICY" \
    --expression "true" --action rate-based-ban \
    --rate-limit-threshold-count "$RATE_COUNT" --rate-limit-threshold-interval-sec 60 \
    --ban-duration-sec "$BAN_SEC" --conform-action allow --exceed-action deny-429 --enforce-on-key IP
  # 大量アクセスの検知（Standard では検知とログのみ）
  g compute security-policies update "$POLICY" --enable-layer7-ddos-defense
  # 既定の許可（優先度 2147483647）はポリシー作成時に入っている
}

lb() {
  echo "# 2) LB（terass.house の前に置く。月額は転送ルール1つ分＋通信量）"
  g compute network-endpoint-groups create "${PREFIX}-mcp-neg" --region "$REGION" \
    --network-endpoint-type serverless --cloud-run-service "$SERVICE"
  g compute backend-services create "${PREFIX}-mcp-backend" --global \
    --load-balancing-scheme EXTERNAL_MANAGED --security-policy "$POLICY" --enable-logging
  g compute backend-services add-backend "${PREFIX}-mcp-backend" --global \
    --network-endpoint-group "${PREFIX}-mcp-neg" --network-endpoint-group-region "$REGION"
  # それ以外のパスは今までどおり Firebase Hosting へ（インターネット NEG）
  g compute network-endpoint-groups create "${PREFIX}-firebase-neg" --global \
    --network-endpoint-type internet-fqdn-port
  g compute network-endpoint-groups update "${PREFIX}-firebase-neg" --global \
    --add-endpoint "fqdn=${FIREBASE_ORIGIN},port=443"
  g compute backend-services create "${PREFIX}-firebase-backend" --global \
    --load-balancing-scheme EXTERNAL_MANAGED --protocol HTTPS --custom-request-header "Host: ${FIREBASE_ORIGIN}"
  g compute backend-services add-backend "${PREFIX}-firebase-backend" --global \
    --global-network-endpoint-group --network-endpoint-group "${PREFIX}-firebase-neg"
  g compute url-maps create "${PREFIX}-urlmap" --global --default-service "${PREFIX}-firebase-backend"
  g compute url-maps add-path-matcher "${PREFIX}-urlmap" --global --path-matcher-name hbf \
    --default-service "${PREFIX}-firebase-backend" --new-hosts "$DOMAIN" \
    --backend-service-path-rules "/mcp/home-buying=${PREFIX}-mcp-backend,/mcp/home-buying/*=${PREFIX}-mcp-backend,/ai/home-buying=${PREFIX}-mcp-backend,/ai/home-buying/*=${PREFIX}-mcp-backend,/go/home-buying/*=${PREFIX}-mcp-backend"
  g compute ssl-certificates create "${PREFIX}-cert" --global --domains "$DOMAIN"
  g compute target-https-proxies create "${PREFIX}-https-proxy" --global \
    --url-map "${PREFIX}-urlmap" --ssl-certificates "${PREFIX}-cert"
  g compute addresses create "${PREFIX}-ip" --global
  g compute forwarding-rules create "${PREFIX}-https" --global --load-balancing-scheme EXTERNAL_MANAGED \
    --address "${PREFIX}-ip" --target-https-proxy "${PREFIX}-https-proxy" --ports 443
  echo "# この後は手作業（README「WAF（Cloud Armor）」の 3〜6）: DNS の切り替え、証明書の発行待ち、ingress の締め付け、環境変数の変更"
}

case "$STEP" in
  policy) policy ;;
  lb) lb ;;
  all) policy; lb ;;
  *) echo "使い方: $0 [policy|lb|all]（既定は表示だけ。APPLY=1 で実行）" >&2; exit 2 ;;
esac
if [[ "$APPLY" != "1" ]]; then echo "# 表示だけ（何も作っていない）。実行するには APPLY=1 を付ける"; fi
