#!/bin/zsh -f
# Swift Testing includes disabled tests in the summary. Check individual events too.
set -eu
setopt pipefail
cd "${0:A:h:h}/Core"
: "${IRIS_TEST_DISCS:?请将 IRIS_TEST_DISCS 指向合成碟根目录}"
[[ -d "$IRIS_TEST_DISCS" ]] || { print -u2 '合成碟目录不存在'; exit 1; }
export JSC_useJIT=false
swift test --no-parallel 2>&1 | LC_ALL=C awk '
{ print }
/^◇ Test run started/ || /^◇ Test case passing / { next }
/^◇ Test .* started\./ { started++ }
/^✔ Test run with / { total = $5; next }
/^✔ Test .* passed after / { passed++ }
/^➜ Test .* skipped/ { skipped++ }
END {
    printf "执行 %d 项，通过 %d 项，跳过 %d 项\n", started, passed, skipped
    if (!total || skipped || started != total || passed != started) exit 1
}'
