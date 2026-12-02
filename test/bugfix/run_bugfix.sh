#!/bin/bash
# 既存の不具合の修正を、不具合が出る入力で確かめる。
# 修正前のバイナリでは、どのケースも FAIL になる。
# 普通の入力で結果が変わらないこと (AddDataHist の修正を含む) は test/golden/run_golden.sh で確かめる。
#
# 使い方 (demo_server, old_stable, llahmos, anno_extract を make したあと):
#   test/bugfix/run_bugfix.sh                  # リポジトリのバイナリを使う
#   test/bugfix/run_bugfix.sh --bin-root DIR   # DIR/demo_server/llahdoc などを使う
#
# 入力は test/golden/inputs の画像を使う。

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
INPUTS="$ROOT_DIR/test/golden/inputs"
BIN_ROOT="$ROOT_DIR"
TIMEOUT=300

while [ $# -gt 0 ]; do
    case "$1" in
        --bin-root) shift; BIN_ROOT="$(cd "$1" && pwd)" ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

DS="$BIN_ROOT/demo_server/llahdoc"
OS="$BIN_ROOT/old_stable/llahdoc"
MOS="$BIN_ROOT/llahmos/llahmos"
ANNEX="$BIN_ROOT/anno_extract/annex"
ACR2="$BIN_ROOT/anno_extract/acr2/acr2"

for b in "$DS" "$OS" "$MOS" "$ANNEX" "$ACR2"; do
    [ -x "$b" ] || { echo "見つからない: $b (先に make する)" >&2; exit 2; }
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/llah_bugfix_XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

# ok <ケース名> / ng <ケース名> <理由>
ok() { echo "  PASS $1"; PASS=$((PASS + 1)); }
ng() { echo "  FAIL $1: $2"; FAIL=$((FAIL + 1)); }

# newcase <ケース名>: ケース用のディレクトリを作り、そのパスを返す
# プログラムのパス用の配列は 128 バイトなので、ケースの中では短い相対パスを使う
newcase() {
    local dir="$WORK/$1"
    mkdir -p "$dir/db" "$dir/out"
    ln -sfn "$INPUTS" "$dir/in"
    echo "$dir"
}

# run <ディレクトリ> <コマンド...>: 標準出力と標準エラーを残し、終了コードを RC に入れる
run() {
    local dir="$1"; shift
    RC=0
    (cd "$dir" && perl -e 'alarm shift; exec @ARGV' "$TIMEOUT" "$@" > stdout.txt 2> stderr.txt) || RC=$?
}

echo "=== 実行 ($BIN_ROOT) ==="

# 1. llahmos: 対応点が 4 組より少ないと、RANSAC で 4 点を選ぶときに範囲外を読んで落ちていた
#    mos_a と jq_rot_jpage01 は別の文書なので、対応点は 3 組しか見つからない
d="$(newcase mos_few_cor)"
run "$d" "$MOS" -h db/ in/mos/mos_a.png in/jp_query/jq_rot_jpage01.png
if [ "$RC" -eq 1 ] && grep -q 'too few corresponding points' "$d/stderr.txt"; then
    ok "llahmos: 対応点が足りないとき、メッセージを出して終了コード 1 で終わる"
else
    ng "llahmos: 対応点が足りないとき" "終了コード $RC"
fi

# 2. annex: ディレクトリ名の . を拡張子の始まりとみなし、出力ファイル名に .png が残っていた
d="$(newcase annex_dotdir)"
mkdir -p "$d/sub/out"
ln -sfn "$ACR2" "$d/sub/acr2"
run "$d/sub" "$ANNEX" -n5 -m5 -d50 -c2 -P ./acr2 -o out/ \
    ../in/annot/orig_page01.png ../in/annot/annot_page01.png
if [ "$RC" -eq 0 ] && [ -f "$d/sub/out/annot_page0110and.jpg" ] && [ -f "$d/sub/out/annot_page01.txt" ]; then
    ok "annex: ../ を含むパスでも出力ファイル名に拡張子が残らない"
else
    ng "annex: ../ を含むパス" "終了コード $RC, 出力: $(ls "$d/sub/out" | tr '\n' ' ')"
fi

# 3. annex: -P と -o のパスが 128 バイトの配列からあふれ、後ろの設定値を壊していた
long="$(printf 'x%.0s' $(seq 1 200))"
for opt in -P -o; do
    d="$(newcase "annex_long$opt")"
    run "$d" "$ANNEX" "$opt" "./$long" in/annot/orig_page01.png in/annot/annot_page01.png
    if [ "$RC" -eq 1 ] && grep -q -- "$opt path is too long" "$d/stderr.txt"; then
        ok "annex: $opt に長すぎるパスを渡すと、メッセージを出して終了コード 1 で終わる"
    else
        ng "annex: $opt に長すぎるパス" "終了コード $RC"
    fi
done

# 4. demo_server / old_stable: 実験モード (-e) の正解判定で、./ で始まる検索質問のパスを
#    登録画像と別の名前とみなし、正しく検索できても失敗に数えていた
for prog in ds os; do
    if [ "$prog" = ds ]; then bin="$DS"; else bin="$OS"; fi
    d="$(newcase "${prog}_experiment")"
    run "$d" "$bin" -c in/reg/ png -h db/
    if [ "$RC" -ne 0 ]; then
        ng "$prog: 実験モード" "DB の構築に失敗 (終了コード $RC)"
        continue
    fi
    run "$d" "$bin" -e -h db/ ./in/reg/page01.png
    if [ "$RC" -eq 0 ] && grep -q '^Accuracy : 1/1' "$d/stdout.txt"; then
        ok "$prog: 実験モードで ./ で始まるパスも正しく判定する"
    else
        ng "$prog: 実験モードで ./ で始まるパス" "終了コード $RC, $(grep '^Accuracy' "$d/stdout.txt")"
    fi
done

echo "=== 結果: 成功 $PASS  失敗 $FAIL ==="
[ "$FAIL" -eq 0 ]
