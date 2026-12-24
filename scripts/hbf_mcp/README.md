# MCP サーバー

住宅購入AIフレームワークを、Claude Code・Claude Desktop などの MCP 対応アプリから使うためのサーバーです。

一問一答の道具ではなく、**相談の状態をサーバーが覚え、分かったことが増えるたびに、関係する計算をまとめた診断レポートを返します**。前提を変えた「もしも」も、保存せずに試せます。計算は `scripts/rentbuy`（`calc/` と `principles/` の手順の実装。文章に書いた数字をテストで再現済み）を使うので、AIが暗算で間違えることはありません。

## インストール

[uv](https://docs.astral.sh/uv/) があれば、リポジトリを取得しなくても1行で登録できます（文章と数値前提はパッケージに同梱しています）。

```bash
# Claude Code
claude mcp add home-buying-framework -- uvx --from git+https://github.com/terass-inc/home-buying-framework hbf-mcp
```

Claude Desktop では、設定ファイル（`claude_desktop_config.json`）に次を追加します。

```json
{
  "mcpServers": {
    "home-buying-framework": {
      "command": "uvx",
      "args": ["--from", "git+https://github.com/terass-inc/home-buying-framework", "hbf-mcp"]
    }
  }
}
```

### URL で追加する（公開後）

サーバーを URL で公開すると、Claude（設定 → コネクタ → カスタムコネクタを追加）、Claude Code（`claude mcp add --transport http home-buying-framework https://<公開URL>/mcp`）、ChatGPT（開発者モードのコネクタ）に、URL を入れるだけで追加できます。

公開用の起動方法は次のとおりです。相談の状態は相談IDそのものに詰めているので、サーバーは何も保存せず、サーバーレスや複数台構成でもそのまま動きます。

```bash
HBF_ALLOWED_HOSTS=mcp.example.com hbf-mcp --http --host 0.0.0.0 --port 8080   # 待ち受けは /mcp
docker build -t hbf-mcp . && docker run -e HBF_ALLOWED_HOSTS=mcp.example.com -p 8080:8080 hbf-mcp
```

`HBF_ALLOWED_HOSTS` には公開するドメインを入れます（DNS リバインディング対策。指定しないとローカルからの接続だけを受け付けます）。

リポジトリを取得済みなら `uv run --with "mcp>=2,<3" python scripts/hbf_mcp/server.py` でも起動できます。

## 相談の流れ

```
start_consultation(facts={物件価格: 5,000万円})
  → 診断レポート：年数別の賃貸 vs 購入、ローン期間、結論が変わる条件
    「居住年数が未確認なので結論は出さない」「次に分かると精度が上がること：きっかけ」
update_facts(きっかけ、居住年数10年、同等物件の家賃16万円 をまとめて)
  → 診断レポートを更新：10年目の差、手残り、損益分岐年（低・中・高・波及率0%）
what_if(居住年数=4年)
  → 主な数字の変化（購入が有利 → 賃貸が有利）。保存はしない
self_check(topic=rent_vs_buy, shows_numbers=true)
  → 回答を送る前に照らす NG 判定と、必ず添える免責文
```

診断レポートの中身：

| 節 | 内容 |
|---|---|
| 前提 | 使った値と出どころ（利用者／仮置き／標準の前提）。仮置きは必ず明示 |
| 賃貸か購入か | 損益分岐年（低・中・高セット、物価が価格に乗らない場合）、居住年数時点の差と売却時の手残り。年数が未確認なら年数別の表 |
| ローン期間 | 35年と20年の毎月返済、売却時点での正味の差、差額の使い道 |
| 待つコスト | 待って得をするための下落率と、過去の下落実績との比較 |
| 借りられる額と借りるべき額 | 銀行の上限と、借りるべき額のために確認すべきこと |
| 購入直後の純資産 | 諸費用で減る分と、手元に残る現金 |
| 結論が変わる条件 | 「居住年数が○年未満なら賃貸が有利」「家賃が月○万円を下回るなら賃貸が有利」など |
| 次に分かると精度が上がること | 次に聞く質問を1つだけ |

## 道具の一覧

| 種類 | 名前 |
|---|---|
| 相談 | `start_consultation`・`update_facts`・`diagnose`・`what_if` |
| ガードレール | `next_step`（次に聞く質問を1つ）・`self_check`（送る前に照らす NG 判定） |
| 計算 | `compare_rent_vs_buy`・`loan_term_comparison`・`loan_schedule`・`wait_cost`・`borrowing_budget`・`balance_sheet`・`selling_costs_breakdown` |
| 参照 | `get_framework`・`list_principles`・`get_principle`・`get_assumptions` |

ほかに、リソース（`framework://lite`、`framework://assumptions`、`framework://principles/{id}`、`framework://cases/{id}`）と、プロンプト（`home_buying_consultation`、`rent_vs_buy_check`、`loan_term_check`）があります。参照と計算の道具には読み取り専用の注釈を付けています。

相談の状態（分かっている事実）は相談IDに詰めて AI とやりとりし、サーバーには保存しません。

## 計測用 URL（MCP 以外）

同じサーバーで、MCP を使わない利用も数えます。ログには IP アドレスや相談の中身を残しません。

| URL | 用途 | 数えるもの |
|---|---|---|
| `https://terass.house/ai/home-buying?src=<媒体>` | AI に読ませる前提の本文（`dist/lite.md`）。「このURLを読んで相談に答えて」と AI に渡す | 読みに来た AI の種類（ChatGPT・Claude・Perplexity などを User-Agent で判別）。キャッシュさせないので取得のたびに数える |
| `https://terass.house/go/home-buying/<行き先>?src=<媒体>` | LP のボタンや記事のリンク。クリックを数えてから転送する | 行き先と媒体ごとのクリック数 |

行き先は `chatgpt`・`claude`（前提の URL を入れた状態で開く）、`lp`、`github`、`text`（前提の本文）だけです。任意の URL には転送しません。`src` は英小文字・数字・`-`・`_` の32字以内で、それ以外は `other` として数えます。

例：note の記事に `https://terass.house/go/home-buying/chatgpt?src=note` を置くと、クリック数と、その後 ChatGPT が前提を読みに来た回数（`src=chatgpt-note`）の両方が取れます。集計は `usage_report.py` で出します。

### GA4 でも見る

同じ記録を GA4 にもイベントとして送ります（`ga4.py`、Measurement Protocol）。AI が前提を読みに来るときはブラウザを通らないため、GTM では数えられないからです。

| GA4 のイベント名 | いつ | パラメータ |
|---|---|---|
| `hbf_fetch` | AI が前提の本文・原則を読みに来た | `doc`・`agent`・`src` |
| `hbf_click` | 計測用リンクが押された | `target`・`src`・`agent` |
| `hbf_mcp_tool` | MCP の道具が呼ばれた | `tool`・`client`・`ok` |

- デプロイ時に手元の環境変数 `GA4_MEASUREMENT_ID`（G-…）と `GA4_API_SECRET` を設定しておくと、`deploy.sh` が Cloud Run に渡します。どちらかがなければ送りません。
- IP アドレス・User-Agent・相談の中身は送りません。`client_id` は毎回ランダムなので、GA4 では「ユーザー数」ではなく「イベント数」で見てください。
- パラメータでの絞り込みには、GA4 の管理画面でカスタムディメンション（イベント スコープ）として `src`・`agent`・`doc`・`target`・`tool`・`client` を登録します。

## WAF（Cloud Armor）を入れる手順（未実施）

いまは terass.house（Firebase Hosting）が `/mcp/home-buying`・`/ai/home-buying`・`/go/home-buying` を Cloud Run に転送しています。守りはアプリ側の `http_guard.py`（回数制限・パスとメソッドの限定・ホストの検査）だけで、次の2つはアプリ側では塞げません。

- Cloud Run の `*.run.app` に直接、`X-Forwarded-Host: terass.house` を付けて来られると、許可したホストとして通る（Firebase 経由と見分けられないため）
- その場合 `X-Forwarded-For` の先頭側を書き換えられるので、利用者ごとの上限（1分60回）は効かず、基盤ごとの上限（1分600回）だけになる

Firebase Hosting には Cloud Armor を付けられないので、terass.house の前に外部アプリケーション ロードバランサ（LB）を置き、3つのパスだけを Cloud Armor 経由で Cloud Run に、それ以外は今までどおり Firebase Hosting に流します。公開している URL は変わりません。

| | 内容 |
|---|---|
| 止めるもの | スキャナ・プロトコル攻撃・パス探索・コマンド実行（最初から遮断）、SQLi・XSS（最初はプレビュー＝記録だけ）、公開パス以外、接続元 IP ごとの回数超過（1分300回で10分締め出し） |
| 費用の目安 | LB の転送ルール 約18ドル/月 ＋ Cloud Armor Standard（ポリシー5ドル＋ルール1ドル×8）約13ドル/月 ＋ 100万リクエストあたり0.75ドル ＋ 通信量。合計で月30ドル台から |
| 作業 | 1〜2 は `waf.sh`、3〜6 は手作業。terass.house 全体の DNS を切り替えるので、terass-house 側の担当と日程を合わせる |

1. ルールを確かめる: `bash scripts/hbf_mcp/waf.sh`（表示だけ。何も作らない）
2. 作る: `APPLY=1 bash scripts/hbf_mcp/waf.sh policy`、続けて `APPLY=1 bash scripts/hbf_mcp/waf.sh lb`（ここから課金が始まる）
3. Firebase 向けの振り分けを確かめる: DNS を切り替える前に、`curl --resolve terass.house:443:<LB の IP> https://terass.house/` でトップページが出ること、`/ai/home-buying` が Cloud Run の応答になることを見る（証明書の発行前は `-k`）。Firebase 側が `Host: terass-house.web.app` で応答しない場合は、URL マップの `hostRewrite` に切り替える
4. DNS: terass.house の A レコードを LB の IP に向ける（`gcloud compute addresses describe hbf-ip --global`）。証明書は DNS が向いてから発行される（〜1時間）
5. 入口を LB だけにする: `INGRESS=internal-and-cloud-load-balancing TRUST_FORWARDED_HOST=0 HOSTS=terass.house bash scripts/hbf_mcp/deploy.sh`。LB は Host をそのまま渡すので `X-Forwarded-Host` を信じる必要がなくなる。最初は `DEBUG_FORWARDING=1` も付け、`X-Forwarded-For` の件数を見て `PROXY_HOPS` を合わせる（LB 経由では「利用者, LB」の2件の想定）
6. 2週間ほど Cloud Armor のログ（`jsonPayload.enforcedSecurityPolicy`）で SQLi・XSS の誤検知を見て、問題がなければ `gcloud compute security-policies rules update 1040 --security-policy hbf-mcp-waf --no-preview`（1050 も同じ）

戻すとき: DNS を Firebase Hosting に戻し、`deploy.sh` を既定値（`INGRESS=all`）で流し直す。LB と Cloud Armor の資源は消さない限り課金が続く。

## テスト

```bash
pip install "mcp>=2,<3"
python3 -m unittest discover -s scripts/tests
```
