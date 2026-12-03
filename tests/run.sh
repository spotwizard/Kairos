#!/usr/bin/env bash

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/kairos_test.XXXXXX") || exit 1
trap 'rm -rf "$TEST_ROOT"' EXIT HUP INT TERM

fail() {
    printf '測試失敗：%s\n' "$1" >&2
    exit 1
}

expect_file() {
    [ -f "$1" ] || fail "找不到檔案 $1"
}

expect_dir() {
    [ -d "$1" ] || fail "找不到目錄 $1"
}

test_syntax() {
    /bin/bash -n \
        "$ROOT/kairos" \
        "$ROOT/organize_raw_by_date.sh" \
        "$ROOT/rename_raw.sh" \
        "$ROOT/afterraw.sh" \
        "$ROOT/multi_select.sh" \
        "$ROOT/search_select.sh" \
        "$ROOT/cloud_offline.sh" \
        "$ROOT/keep_awake.sh" \
        "$ROOT/ascii_input.sh" \
        "$ROOT/tests/run.sh" || fail "Shell 語法檢查未通過"

    # macOS 內建 bash 3.2 會把緊接在 $變數 後面的中文字元當成變數名稱的一部分，必須寫成 ${變數}
    if LC_ALL=C grep -n $'\\$[A-Za-z_][A-Za-z0-9_]*[\x80-\xff]' \
        "$ROOT/kairos" \
        "$ROOT/organize_raw_by_date.sh" \
        "$ROOT/rename_raw.sh" \
        "$ROOT/afterraw.sh" \
        "$ROOT/multi_select.sh" \
        "$ROOT/search_select.sh" \
        "$ROOT/cloud_offline.sh" \
        "$ROOT/keep_awake.sh" \
        "$ROOT/ascii_input.sh"; then
        fail "變數後面緊接非 ASCII 字元時必須加大括號"
    fi
}

test_organize_raw_by_date() {
    local test_dir="$TEST_ROOT/organize"
    local source_dir="$test_dir/source/DCIM"
    local target_root="$test_dir/target"
    local mock_bin="$test_dir/bin"
    local test_script="$test_dir/organize_raw_by_date.sh"
    local output

    mkdir -p "$source_dir/相機 A" "$target_root" "$mock_bin"
    sed \
        -e "s|^SOURCE_DIR=.*|SOURCE_DIR=\"$source_dir\"|" \
        -e "s|^TARGET_ROOT=.*|TARGET_ROOT=\"$target_root\"|" \
        "$ROOT/organize_raw_by_date.sh" > "$test_script"
    chmod +x "$test_script"

    cat > "$mock_bin/exiftool" <<'MOCK'
#!/usr/bin/env bash

for argument in "$@"; do
    if [ "$argument" = "-s3" ]; then
        source=${!#}
        case "${source##*/}" in
            ORIGINAL.*) printf '20260815\n' ;;
            FALLBACK.*) printf '20260816\n' ;;
            NO_DATE.*) ;;
        esac
        exit 0
    fi
done

# 空間檢查用的清單：大小、DateTimeOriginal、CreateDate、路徑
for argument in "$@"; do
    if [ "$argument" = "-p" ]; then
        while IFS= read -r -d '' source; do
            size=$(wc -c < "$source" | tr -d ' ')
            if [ -n "${MOCK_FILE_SIZE:-}" ]; then
                size="$MOCK_FILE_SIZE"
            fi
            case "${source##*/}" in
                ORIGINAL.*) printf '%s\t20260815\t-\t%s\n' "$size" "$source" ;;
                FALLBACK.*) printf '%s\t-\t20260816\t%s\n' "$size" "$source" ;;
                *) printf '%s\t-\t-\t%s\n' "$size" "$source" ;;
            esac
        done < <(find "${!#}" -type f -print0)
        exit 0
    fi
done

if [ "${MOCK_SKIP_COPY:-0}" = "1" ]; then
    exit 2
fi
if [ "${MOCK_OTHER_ERROR:-0}" = "1" ]; then
    printf 'Error: simulated read failure\n' >&2
    exit 3
fi

date_pattern=""
condition=""
previous=""
for argument in "$@"; do
    if [ "$previous" = "-d" ]; then
        date_pattern="$argument"
    fi
    if [ "$previous" = "-if" ]; then
        condition="$argument"
    fi
    previous="$argument"
done

source_root=${!#}
duplicate_count=0
while IFS= read -r -d '' source; do
    name=${source##*/}
    date=""
    case "$condition:$name" in
        *'not defined $DateTimeOriginal'*:FALLBACK.*) date="20260816" ;;
        *'not defined $DateTimeOriginal'*:*) ;;
        *'defined $DateTimeOriginal'*:ORIGINAL.*) date="20260815" ;;
    esac
    [ -n "$date" ] || continue
    destination=${date_pattern//%Y%m%d/$date}
    mkdir -p "$destination"
    if [ -e "$destination/$name" ]; then
        printf "Error: '%s' already exists - %s\n" "$destination/$name" "$source" >&2
        duplicate_count=$((duplicate_count + 1))
    else
        cp "$source" "$destination/$name"
    fi
done < <(find "$source_root" -type f -print0)

if [ "$duplicate_count" -gt 0 ]; then
    exit 1
fi
exit 0
MOCK
    chmod +x "$mock_bin/exiftool"

    cat > "$mock_bin/diskutil" <<'MOCK'
#!/usr/bin/env bash

printf '%s\n' "$*" >> "$MOCK_DISKUTIL_LOG"
if [ "${MOCK_EJECT_FAIL:-0}" = "1" ]; then
    printf 'Volume failed to eject\n' >&2
    exit 1
fi
MOCK
    chmod +x "$mock_bin/diskutil"
    export KAIROS_DISKUTIL_BIN="$mock_bin/diskutil"
    export KAIROS_EJECT_RETRY_SECONDS=0
    export MOCK_DISKUTIL_LOG="$test_dir/diskutil.log"
    : > "$MOCK_DISKUTIL_LOG"

    cat > "$mock_bin/df" <<'MOCK'
#!/usr/bin/env bash

printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf '/dev/disk3s5 488245288 100000000 %s 50%% /System/Volumes/Data\n' "${MOCK_DF_AVAILABLE_KB:-300000000}"
MOCK
    chmod +x "$mock_bin/df"

    printf 'ORIGINAL' > "$source_dir/相機 A/ORIGINAL.ArW"
    printf 'FALLBACK' > "$source_dir/相機 A/FALLBACK.CR2"

    # 硬碟空間不足時不複製、不退出記憶卡，並回報還差多少（2 個各 3 GB 的檔案，可用 4 GB）
    if output=$(MOCK_FILE_SIZE=3000000000 MOCK_DF_AVAILABLE_KB=3906250 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "硬碟空間不足時應該失敗：$output"
    fi
    [[ "$output" = *"目前無法複製檔案，尚需2.00GB硬碟空間"* ]] || fail "未回報尚需多少空間：$output"
    [ ! -e "$target_root/20260815" ] || fail "硬碟空間不足時不應複製檔案"
    [ ! -s "$MOCK_DISKUTIL_LOG" ] || fail "硬碟空間不足時不應退出記憶卡"

    # 空間剛好足夠時直接開始複製，不顯示空間訊息
    if ! output=$(MOCK_FILE_SIZE=2000000000 MOCK_DF_AVAILABLE_KB=3906250 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "空間剛好足夠時應繼續複製：$output"
    fi
    [[ "$output" != *"硬碟空間"* ]] || fail "空間足夠時不應顯示空間訊息：$output"
    # 不足 1 GB 的差額以 MB 表示，並無條件進位
    rm -rf "$target_root/20260815" "$target_root/20260816"
    : > "$MOCK_DISKUTIL_LOG"
    if output=$(MOCK_FILE_SIZE=2000000001 MOCK_DF_AVAILABLE_KB=3906250 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "只差幾個位元組時也應該失敗：$output"
    fi
    [[ "$output" = *"目前無法複製檔案，尚需0.1MB硬碟空間"* ]] || fail "差額應無條件進位：$output"

    if ! output=$(PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "RAW 日期分類預期成功：$output"
    fi
    expect_file "$target_root/20260815/ORIGINAL.ArW"
    expect_file "$target_root/20260816/FALLBACK.CR2"
    [[ "$output" = *"驗證進度："*"100% (2/2)"* ]] || fail "驗證進度條未完成到 100%：$output"
    [ "$(cat "$MOCK_DISKUTIL_LOG")" = "eject $test_dir/source" ] || fail "傳輸成功後應退出記憶卡：$(cat "$MOCK_DISKUTIL_LOG")"
    [[ "$output" = *"已退出記憶卡"* ]] || fail "未提示已退出記憶卡：$output"
    expect_file "$source_dir/相機 A/ORIGINAL.ArW"

    # 退出失敗時重試，仍失敗則提示手動退出，但傳輸本身算成功
    : > "$MOCK_DISKUTIL_LOG"
    if ! output=$(MOCK_EJECT_FAIL=1 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "退出記憶卡失敗不應讓傳輸失敗：$output"
    fi
    [ "$(wc -l < "$MOCK_DISKUTIL_LOG" | tr -d ' ')" = 3 ] || fail "退出記憶卡失敗時應重試 3 次"
    [[ "$output" = *"無法退出記憶卡"* ]] || fail "退出失敗時應提示手動退出：$output"
    : > "$MOCK_DISKUTIL_LOG"

    if ! output=$(PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "目的檔內容相同時不應該失敗：$output"
    fi
    [[ "$output" = *"已存在，略過複製並交由內容驗證：2 個 RAW 檔案"* ]] || fail "未摘要已存在的 RAW：$output"
    [[ "$output" != *"already exists"* ]] || fail "不應把已存在且相同的 RAW 顯示成 Error"

    # 檔案都已在目的地時不需要空間，硬碟全滿也不應擋下
    if ! output=$(MOCK_DF_AVAILABLE_KB=0 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "沒有新檔案時硬碟全滿也應通過：$output"
    fi
    : > "$MOCK_DISKUTIL_LOG"

    if output=$(MOCK_OTHER_ERROR=1 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "非重複檔案的 ExifTool 錯誤不應被忽略"
    fi
    [[ "$output" = *"simulated read failure"* ]] || fail "真正的 ExifTool 錯誤沒有保留"
    [ ! -s "$MOCK_DISKUTIL_LOG" ] || fail "傳輸失敗時不應退出記憶卡"

    printf 'DIFFERENT' > "$target_root/20260815/ORIGINAL.ArW"
    if output=$(MOCK_SKIP_COPY=1 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "內容不一致時應該失敗"
    fi
    [[ "$output" = *"檔案內容不一致"* ]] || fail "未回報內容不一致"

    printf 'ORIGINAL' > "$target_root/20260815/ORIGINAL.ArW"
    rm -f "$target_root/20260816/FALLBACK.CR2"
    if output=$(MOCK_SKIP_COPY=1 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "目的檔缺失時應該失敗"
    fi
    [[ "$output" = *"找不到目的地檔案"* ]] || fail "未回報目的檔缺失"

    printf 'FALLBACK' > "$target_root/20260816/FALLBACK.CR2"
    printf 'NO DATE' > "$source_dir/相機 A/NO_DATE.DNG"
    if output=$(MOCK_SKIP_COPY=1 PATH="$mock_bin:$PATH" "$test_script" 2>&1); then
        fail "缺少拍攝日期時應該失敗"
    fi
    [[ "$output" = *"缺少或無效的 DateTimeOriginal/CreateDate"* ]] || fail "未回報日期 metadata 缺失"
    [ ! -s "$MOCK_DISKUTIL_LOG" ] || fail "驗證失敗時不應退出記憶卡"
    unset KAIROS_DISKUTIL_BIN KAIROS_EJECT_RETRY_SECONDS MOCK_DISKUTIL_LOG
}

test_rename_raw() {
    local test_dir="$TEST_ROOT/rename"
    local source_dir="$test_dir/Transfer"
    local target_root="$test_dir/攝影"
    local test_script="$test_dir/rename_raw.sh"
    local project="$target_root/店家 A"

    mkdir -p "$source_dir/店家 A-20260815" "$source_dir/不處理" "$source_dir/空店-20260815" "$target_root"
    printf 'ARW' > "$source_dir/店家 A-20260815/IMG0001.ARW"
    printf 'DNG' > "$source_dir/店家 A-20260815/IMG0002.dng"
    printf 'CR2' > "$source_dir/店家 A-20260815/20260815_IMG0003.CR2"
    printf 'KEEP' > "$source_dir/不處理/IMG0004.ARW"
    printf 'TEXT' > "$source_dir/空店-20260815/readme.txt"

    sed \
        -e "s|^SOURCE_DIR=.*|SOURCE_DIR=\"$source_dir\"|" \
        -e "s|TARGET_DIR=\"/Users/robbie/Library/CloudStorage/GoogleDrive-robbie1985216@gmail.com/我的雲端硬碟/__攝影/\${store_name}\"|TARGET_DIR=\"$target_root/\${store_name}\"|" \
        "$ROOT/rename_raw.sh" > "$test_script"
    chmod +x "$test_script"
    "$test_script" > "$test_dir/output.log" 2>&1 || fail "Transfer RAW 搬移程序失敗"

    expect_dir "$project/RAW"
    expect_dir "$project/PSD"
    expect_dir "$project/IG"
    expect_dir "$project/FB"
    expect_file "$project/RAW/20260815_IMG0001.ARW"
    expect_file "$project/RAW/20260815_IMG0002.dng"
    expect_file "$project/RAW/20260815_IMG0003.CR2"
    expect_file "$source_dir/不處理/IMG0004.ARW"
    [ ! -e "$source_dir/店家 A-20260815/IMG0001.ARW" ] || fail "ARW 來源檔未搬移"
}

write_dashboard_mocks() {
    local mock_dir="$TEST_ROOT/dashboard"

    mkdir -p "$mock_dir/photos/Stone House/RAW" "$mock_dir/photos/New Project/IG" "$mock_dir/photos/Empty" \
        "$mock_dir/photos/咖啡/RAW" "$mock_dir/photos/街拍" "$mock_dir/photos/夕陽" \
        "$mock_dir/photos/橋樑" "$mock_dir/photos/人像"
    touch -t 202608260000 "$mock_dir/photos/咖啡/RAW/photo.ARW"
    # 「__」加數字開頭的目錄要排除；「__」加非數字、單一底線加數字的目錄仍列出
    mkdir -p "$mock_dir/photos/__2025/RAW" "$mock_dir/photos/__01 舊案" "$mock_dir/photos/__Archive" "$mock_dir/photos/_1 Note"
    touch -t 202608270000 "$mock_dir/photos/__2025/RAW/photo.ARW"
    touch -t 202608010000 "$mock_dir/photos/Stone House/RAW/photo.ARW" "$mock_dir/photos/Stone House/RAW/photo2.raw"
    touch -t 202608160000 "$mock_dir/photos/New Project/IG/photo.JpEg"
    touch -t 202608200000 "$mock_dir/photos/Stone House/RAW/photo.xmp" "$mock_dir/photos/Stone House"
    mkdir -p "$mock_dir/photos/Stone House/PSD"
    touch -t 202608010000 "$mock_dir/photos/Stone House/PSD/photo.psd" "$mock_dir/photos/Stone House/PSD/other.PSD" \
        "$mock_dir/photos/Stone House/PSD/notes.txt"
    # 隱藏目錄與攝影目錄根層的照片都不是專案，不應出現在專案清單
    mkdir -p "$mock_dir/photos/.cache/RAW"
    touch -t 202608250000 "$mock_dir/photos/.cache/RAW/hidden.ARW" "$mock_dir/photos/loose.jpg"
    printf 'Stone House\n' > "$mock_dir/current_photo_edit_dir"
    cat > "$mock_dir/gum" <<'MOCK'
#!/usr/bin/env bash

command_name="$1"
shift
case "$command_name" in
    style) printf '%s\n' "${!#}" ;;
    choose)
        header=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --header) header="$2"; shift 2 ;;
                --height) shift 2 ;;
                --) shift; break ;;
                *) exit 2 ;;
            esac
        done
        printf '%s' "$header" >> "$KAIROS_MENU_LOG"
        printf '\t%s' "$@" >> "$KAIROS_MENU_LOG"
        printf '\n' >> "$KAIROS_MENU_LOG"
        IFS= read -r selection || exit 130
        index=1
        for option in "$@"; do
            if [ "$selection" = "$index" ]; then
                printf '%s\n' "$option"
                exit 0
            fi
            index=$((index + 1))
        done
        exit 130
        ;;
    confirm)
        printf 'confirm' >> "$KAIROS_MENU_LOG"
        printf '\t%s' "$@" >> "$KAIROS_MENU_LOG"
        printf '\n' >> "$KAIROS_MENU_LOG"
        IFS= read -r selection || exit 130
        [ "$selection" = "y" ]
        ;;
    *) exit 2 ;;
esac
MOCK
    chmod +x "$mock_dir/gum"

    cat > "$mock_dir/multi-select" <<'MOCK'
#!/usr/bin/env bash

# 以逗號分隔序號模擬勾選，例如 2,3；其他輸入視為按 Esc
# kairos 必須以 --exclusive-first 呼叫，讓「全部」與個別檔名互斥
[ "$1" = "--exclusive-first" ] || exit 3
shift
printf '%s' "$1" >> "$KAIROS_MENU_LOG"
shift
printf '\t%s' "$@" >> "$KAIROS_MENU_LOG"
printf '\n' >> "$KAIROS_MENU_LOG"
IFS= read -r selection || exit 1
found=false
IFS=',' read -r -a picks <<< "$selection"
for pick in "${picks[@]}"; do
    index=1
    for option in "$@"; do
        if [ "$pick" = "$index" ]; then
            printf '%s\n' "$option"
            found=true
        fi
        index=$((index + 1))
    done
done
[ "$found" = true ] || exit 1
MOCK
    chmod +x "$mock_dir/multi-select"

    # 以序號模擬選定專案；其他輸入視為按 Esc
    cat > "$mock_dir/search-select" <<'MOCK'
#!/usr/bin/env bash

printf '%s' "$1" >> "$KAIROS_MENU_LOG"
shift
printf '\t%s' "$@" >> "$KAIROS_MENU_LOG"
printf '\n' >> "$KAIROS_MENU_LOG"
IFS= read -r selection || exit 1
index=1
for option in "$@"; do
    if [ "$selection" = "$index" ]; then
        printf '%s\n' "$option"
        exit 0
    fi
    index=$((index + 1))
done
exit 1
MOCK
    chmod +x "$mock_dir/search-select"

    for worker in organize-worker rename-worker afterraw-worker; do
        cat > "$mock_dir/$worker" <<'MOCK'
#!/usr/bin/env bash

printf '%s' "${0##*/}" >> "$KAIROS_WORKER_LOG"
for argument in "$@"; do
    printf '\t%s' "$argument" >> "$KAIROS_WORKER_LOG"
done
printf '\n' >> "$KAIROS_WORKER_LOG"
exit "${KAIROS_FAKE_STATUS:-0}"
MOCK
        chmod +x "$mock_dir/$worker"
    done
}

write_keep_awake_mock() {
    cat > "$TEST_ROOT/dashboard/keep-awake" <<'MOCK'
#!/usr/bin/env bash

printf 'keep-awake\n' >> "$KAIROS_KEEP_AWAKE_LOG"
exec "$@"
MOCK
    chmod +x "$TEST_ROOT/dashboard/keep-awake"
}

set_input_queue() {
    : > "$TEST_ROOT/dashboard/queue"
    for value in "$@"; do
        printf '%s\n' "$value" >> "$TEST_ROOT/dashboard/queue"
    done
}

run_dashboard() {
    local status=0
    KAIROS_GUM_BIN="$TEST_ROOT/dashboard/gum" \
    KAIROS_WORKER_LOG="$TEST_ROOT/dashboard/workers.log" \
    KAIROS_MENU_LOG="$TEST_ROOT/dashboard/menus.log" \
    KAIROS_ORGANIZE_SCRIPT="$TEST_ROOT/dashboard/organize-worker" \
    KAIROS_RENAME_SCRIPT="$TEST_ROOT/dashboard/rename-worker" \
    KAIROS_AFTERRAW_SCRIPT="$TEST_ROOT/dashboard/afterraw-worker" \
    KAIROS_MULTI_SELECT_SCRIPT="$TEST_ROOT/dashboard/multi-select" \
    KAIROS_SEARCH_SELECT_SCRIPT="$TEST_ROOT/dashboard/search-select" \
    KAIROS_KEEP_AWAKE_SCRIPT="$TEST_ROOT/dashboard/keep-awake" \
    KAIROS_KEEP_AWAKE_LOG="$TEST_ROOT/dashboard/keep-awake.log" \
    KAIROS_PHOTO_ROOT="$TEST_ROOT/dashboard/photos" \
    KAIROS_CURRENT_EDIT_FILE="$TEST_ROOT/dashboard/current_photo_edit_dir" \
    KAIROS_FAKE_STATUS="${KAIROS_FAKE_STATUS:-0}" \
        "$ROOT/kairos" < "$TEST_ROOT/dashboard/queue" > "$TEST_ROOT/dashboard/output.log" 2>&1 || status=$?
    return "$status"
}

expect_dashboard_call() {
    local expected="$1"
    local actual
    actual=$(sed -n '1p' "$TEST_ROOT/dashboard/workers.log" 2>/dev/null || true)
    [ "$actual" = "$expected" ] || fail "TUI dispatch 不符：預期「${expected}」，實際「${actual}」"
}

reset_dashboard_log() {
    : > "$TEST_ROOT/dashboard/workers.log"
    : > "$TEST_ROOT/dashboard/menus.log"
    : > "$TEST_ROOT/dashboard/keep-awake.log"
}

# 傳輸記憶卡、轉移 RAW、後置輸出要經由防止睡眠程式執行；需要操作畫面的操作不經過
expect_keep_awake() {
    if [ "$1" = true ]; then
        [ -s "$TEST_ROOT/dashboard/keep-awake.log" ] || fail "$2 應經由防止睡眠程式執行"
    else
        [ ! -s "$TEST_ROOT/dashboard/keep-awake.log" ] || fail "$2 不應經由防止睡眠程式執行"
    fi
}

test_dashboard() {
    local pause=""
    local status=0

    write_dashboard_mocks
    write_keep_awake_mock

    reset_dashboard_log
    set_input_queue "1" "$pause" "esc"
    run_dashboard || fail "記憶卡選單執行失敗"
    expect_dashboard_call "organize-worker"
    expect_keep_awake true "傳輸記憶卡 RAW 檔案"
    [ "$(sed -n '1p' "$TEST_ROOT/dashboard/menus.log")" = $'選擇要進行的程序（ESC 離開）\t1  傳輸記憶卡 RAW 檔案\t2  轉移 RAW 檔案\t3  修圖' ] \
        || fail "主選單應使用方向鍵選單並顯示完整選項"

    reset_dashboard_log
    set_input_queue "2" "$pause" "esc"
    run_dashboard || fail "Transfer 選單執行失敗"
    expect_dashboard_call "rename-worker"
    expect_keep_awake true "轉移 RAW 檔案"

    reset_dashboard_log
    set_input_queue "3" "1" "1" "y" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 重新修圖選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--redo\tNew Project'
    expect_keep_awake false "重新修圖"
    grep -F $'confirm\t--default=false' "$TEST_ROOT/dashboard/menus.log" > /dev/null \
        || fail "重新修圖執行前應要求確認，且預設為取消"

    reset_dashboard_log
    set_input_queue "3" "1" "1" "n" "esc" "esc" "esc"
    run_dashboard || fail "取消重新修圖後返回選單失敗"
    [ ! -s "$TEST_ROOT/dashboard/workers.log" ] || fail "取消重新修圖不應執行 worker"

    reset_dashboard_log
    set_input_queue "3" "1" "2" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 前置選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--pre\tNew Project'
    expect_keep_awake false "前置作業"
    [ "$(sed -n '2p' "$TEST_ROOT/dashboard/menus.log")" = $'選擇修圖專案（輸入文字搜尋，ESC 返回主選單）\tNew Project\tStone House\tEmpty\t_1 Note\t__Archive' ] \
        || fail "應先列出專案，依照片修改時間排序，忽略上次專案、目錄及 XMP 的修改時間，並排除「__」加數字開頭的目錄"
    [ "$(sed -n '3p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：New Project（ESC 返回專案清單）\t1  重新修圖\t2  前置作業\t3  載入 RAW\t4  開啟 PSD 檔案\t5  輸出PSD+IG+FB\t6  輸出PSD\t7  輸出IG+FB\t8  輸出IG\t9  輸出FB' ] \
        || fail "選定專案後的操作選項不符"
    [ "$(sed -n '4p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：New Project（ESC 返回專案清單）\t1  重新修圖\t2  前置作業\t3  載入 RAW\t4  開啟 PSD 檔案\t5  輸出PSD+IG+FB\t6  輸出PSD\t7  輸出IG+FB\t8  輸出IG\t9  輸出FB' ] \
        || fail "AfterRAW 程序完成後應自動返回目前專案的操作選單"
    ! grep -F "按 Enter 返回儀表板" "$TEST_ROOT/dashboard/output.log" > /dev/null \
        || fail "AfterRAW 程序完成後不應要求按 Enter 返回儀表板"
    ! grep -F "按 Enter 返回選單" "$TEST_ROOT/dashboard/output.log" > /dev/null \
        || fail "AfterRAW 程序成功時不應停住等待 Enter"

    reset_dashboard_log
    set_input_queue "3" "2" "3" "1" "$pause" "esc" "esc" "esc"
    KAIROS_FAKE_STATUS=5 run_dashboard || status=$?
    grep -F "按 Enter 返回選單" "$TEST_ROOT/dashboard/output.log" > /dev/null \
        || fail "AfterRAW 程序失敗時應停住，讓使用者看到錯誤訊息"
    status=0

    reset_dashboard_log
    set_input_queue "3" "2" "3" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 載入選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--load-raw\tStone House'
    expect_keep_awake false "載入 RAW"

    reset_dashboard_log
    set_input_queue "3" "2" "4" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 開啟 PSD 選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--open-psd\tStone House'
    expect_keep_awake false "開啟 PSD 檔案"

    reset_dashboard_log
    set_input_queue "3" "2" "5" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 輸出PSD+IG+FB 選單執行失敗"
    expect_dashboard_call $'afterraw-worker\tStone House'
    expect_keep_awake true "輸出PSD+IG+FB"
    [ "$(sed -n '4p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：Stone House｜輸出PSD+IG+FB｜選擇 RAW 檔案\t全部 RAW 檔案\tphoto.ARW\tphoto2.raw' ] \
        || fail "輸出PSD+IG+FB 根據 RAW 產生，應列出 RAW 檔名"

    reset_dashboard_log
    set_input_queue "3" "2" "6" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 輸出PSD 選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--make-psd\tStone House'
    expect_keep_awake true "輸出PSD"
    [ "$(sed -n '4p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：Stone House｜輸出PSD｜選擇 RAW 檔案\t全部 RAW 檔案\tphoto.ARW\tphoto2.raw' ] \
        || fail "輸出PSD 根據 RAW 產生，應列出 RAW 檔名"

    reset_dashboard_log
    set_input_queue "3" "2" "7" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 輸出IG+FB 選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--ig\t--fb\tStone House'
    expect_keep_awake true "輸出IG+FB"
    [ "$(sed -n '4p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：Stone House｜輸出IG+FB｜選擇 RAW 檔案\t全部 RAW 檔案\tphoto.ARW\tphoto2.raw' ] \
        || fail "輸出IG+FB 沒有 PSD 時要從 RAW 建立 PSD，應列出 RAW 檔名"

    reset_dashboard_log
    set_input_queue "3" "2" "8" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 輸出IG 選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--ig\tStone House'
    expect_keep_awake true "輸出IG"

    reset_dashboard_log
    set_input_queue "3" "2" "9" "1" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 輸出FB 選單執行失敗"
    expect_dashboard_call $'afterraw-worker\t--fb\tStone House'
    expect_keep_awake true "輸出FB"

    reset_dashboard_log
    set_input_queue "3" "2" "3" "2" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 指定 RAW 載入執行失敗"
    expect_dashboard_call $'afterraw-worker\t--load-raw\t--file\tphoto.ARW\tStone House'
    [ "$(sed -n '4p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：Stone House｜載入 RAW｜選擇 RAW 檔案\t全部 RAW 檔案\tphoto.ARW\tphoto2.raw' ] \
        || fail "RAW 檔案選單應列出全部選項與 RAW 檔名，以 ESC 返回，且不列出 sidecar"

    reset_dashboard_log
    set_input_queue "3" "2" "6" "2" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 指定 RAW 輸出PSD 執行失敗"
    expect_dashboard_call $'afterraw-worker\t--make-psd\t--file\tphoto.ARW\tStone House'
    expect_keep_awake true "指定 RAW 的輸出PSD"

    reset_dashboard_log
    set_input_queue "3" "2" "9" "2" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 指定 RAW 輸出FB 執行失敗"
    expect_dashboard_call $'afterraw-worker\t--fb\t--file\tphoto.ARW\tStone House'
    expect_keep_awake true "指定 RAW 的輸出FB"
    grep -F "AfterRAW｜輸出FB｜photo.ARW" "$TEST_ROOT/dashboard/output.log" > /dev/null \
        || fail "指定 RAW 輸出FB 時程序標題應顯示 RAW 檔名"

    reset_dashboard_log
    set_input_queue "3" "2" "1" "2" "y" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 指定 RAW 重新修圖執行失敗"
    expect_dashboard_call $'afterraw-worker\t--redo\t--file\tphoto.ARW\tStone House'
    grep -F "photo.ARW 的 .xmp、.acr 檔案" "$TEST_ROOT/dashboard/menus.log" > /dev/null \
        || fail "指定 RAW 重新修圖的確認訊息應寫出檔名"

    reset_dashboard_log
    set_input_queue "3" "2" "3" "2,3" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 多選 RAW 載入執行失敗"
    expect_dashboard_call $'afterraw-worker\t--load-raw\t--file\tphoto.ARW\t--file\tphoto2.raw\tStone House'
    grep -F "AfterRAW｜載入 RAW｜2 個 RAW 檔案" "$TEST_ROOT/dashboard/output.log" > /dev/null \
        || fail "多選 RAW 時程序標題應顯示檔案數量"

    reset_dashboard_log
    set_input_queue "3" "2" "1" "2,3" "y" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 多選 RAW 重新修圖執行失敗"
    expect_dashboard_call $'afterraw-worker\t--redo\t--file\tphoto.ARW\t--file\tphoto2.raw\tStone House'
    grep -F "photo.ARW、photo2.raw 的 .xmp、.acr 檔案" "$TEST_ROOT/dashboard/menus.log" > /dev/null \
        || fail "多選 RAW 重新修圖的確認訊息應列出所有檔名"

    reset_dashboard_log
    set_input_queue "3" "2" "4" "2,3" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 指定 PSD 開啟執行失敗"
    expect_dashboard_call $'afterraw-worker\t--open-psd\t--file\tother.PSD\t--file\tphoto.psd\tStone House'
    [ "$(sed -n '4p' "$TEST_ROOT/dashboard/menus.log")" = $'專案：Stone House｜開啟 PSD 檔案｜選擇 PSD 檔案\t全部 PSD 檔案\tother.PSD\tphoto.psd' ] \
        || fail "開啟 PSD 檔案應列出 PSD 目錄內的 .psd 檔名，而不是 RAW 檔名"
    grep -F "AfterRAW｜開啟 PSD 檔案｜2 個 PSD 檔案" "$TEST_ROOT/dashboard/output.log" > /dev/null \
        || fail "多選 PSD 時程序標題應顯示 PSD 檔案數量"

    reset_dashboard_log
    set_input_queue "3" "2" "5" "1,3" "esc" "esc" "esc"
    run_dashboard || fail "AfterRAW 勾選全部 RAW 執行失敗"
    expect_dashboard_call $'afterraw-worker\tStone House'

    reset_dashboard_log
    set_input_queue "3" "2" "3" "esc" "esc" "esc" "esc"
    run_dashboard || fail "RAW 檔案選單按 ESC 返回操作選單失敗"
    [ ! -s "$TEST_ROOT/dashboard/workers.log" ] || fail "RAW 檔案選單返回時不應執行 worker"
    [ "$(sed -n '5p' "$TEST_ROOT/dashboard/menus.log" | cut -f1)" = "專案：Stone House（ESC 返回專案清單）" ] \
        || fail "RAW 檔案選單返回後應回到目前專案的操作選單"

    reset_dashboard_log
    set_input_queue "3" "esc" "esc"
    run_dashboard || fail "AfterRAW 取消返回失敗"
    [ ! -s "$TEST_ROOT/dashboard/workers.log" ] || fail "取消選單不應執行 worker"
    [ "$(cut -f1 "$TEST_ROOT/dashboard/menus.log" | tr '\n' '|')" = "選擇要進行的程序（ESC 離開）|選擇修圖專案（輸入文字搜尋，ESC 返回主選單）|選擇要進行的程序（ESC 離開）|" ] \
        || fail "專案清單按 ESC 應返回主選單"

    reset_dashboard_log
    set_input_queue "3" "1" "esc" "2" "8" "1" "esc" "esc" "esc"
    run_dashboard || fail "操作選單 ESC 後重新選擇專案失敗"
    expect_dashboard_call $'afterraw-worker\t--ig\tStone House'
    [ "$(wc -l < "$TEST_ROOT/dashboard/menus.log" | tr -d ' ')" = 9 ] \
        || fail "重新選擇專案應再次顯示專案與操作選單"

    reset_dashboard_log
    set_input_queue "3" "cancel" "esc"
    run_dashboard || fail "取消專案選擇失敗"
    [ ! -s "$TEST_ROOT/dashboard/workers.log" ] || fail "尚未選定專案不應執行 worker"

    reset_dashboard_log
    set_input_queue "3" "1" "esc" "esc" "esc"
    run_dashboard || fail "取消操作後返回專案清單失敗"
    [ ! -s "$TEST_ROOT/dashboard/workers.log" ] || fail "尚未選定操作不應執行 worker"
    [ "$(cut -f1 "$TEST_ROOT/dashboard/menus.log" | tr '\n' '|')" = "選擇要進行的程序（ESC 離開）|選擇修圖專案（輸入文字搜尋，ESC 返回主選單）|專案：New Project（ESC 返回專案清單）|選擇修圖專案（輸入文字搜尋，ESC 返回主選單）|選擇要進行的程序（ESC 離開）|" ] \
        || fail "操作選單按 ESC 應返回專案清單，專案清單再按 ESC 返回主選單"

    mv "$TEST_ROOT/dashboard/photos" "$TEST_ROOT/dashboard/saved-photos"
    reset_dashboard_log
    set_input_queue "3" "$pause" "esc"
    run_dashboard || fail "空專案清單應能返回主選單"
    [ ! -s "$TEST_ROOT/dashboard/workers.log" ] || fail "空專案清單不應執行 worker"

    reset_dashboard_log
    set_input_queue "1" "$pause" "esc"
    KAIROS_FAKE_STATUS=7 run_dashboard || status=$?
    [ "$status" -eq 7 ] || fail "worker 失敗狀態未由 kairos 傳回（實際 ${status}）：$(sed -n '1,20p' "$TEST_ROOT/dashboard/output.log")"
}

test_afterraw_redo_arguments() {
    local output

    if output=$(/bin/bash "$ROOT/afterraw.sh" --redo --date 20260815 "專案" 2>&1); then
        fail "--redo 搭配 --date 應該失敗"
    fi
    [[ "$output" = *"--redo 是獨立重新修圖模式"* ]] || fail "未回報 --redo 參數衝突：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --redo --ig "專案" 2>&1); then
        fail "--redo 搭配 --ig 應該失敗"
    fi
    [[ "$output" = *"--redo 是獨立重新修圖模式"* ]] || fail "未回報 --redo 參數衝突：$output"
}

test_afterraw_file_arguments() {
    local output

    if output=$(/bin/bash "$ROOT/afterraw.sh" --pre --file 20260815_IMG0001.ARW --date 20260815 "專案" 2>&1); then
        fail "--file 搭配 --date 應該失敗"
    fi
    [[ "$output" = *"--file 不能與 --date 同時使用"* ]] || fail "未回報 --file 參數衝突：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --pre --file ../20260815_IMG0001.ARW "專案" 2>&1); then
        fail "--file 包含路徑應該失敗"
    fi
    [[ "$output" = *"--file 必須是檔名，不能包含路徑"* ]] || fail "未回報 --file 格式錯誤：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --pre --file 20260815_IMG0001.ARW --file 20260815_IMG0002.xmp "專案" 2>&1); then
        fail "多個 --file 中有非 RAW 檔應該失敗"
    fi
    [[ "$output" = *"--file 必須是 RAW 目錄內的 .ARW 或 .RAW 檔名"* ]] || fail "未檢查每一個 --file：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --pre --file 20260815_IMG0001.xmp "專案" 2>&1); then
        fail "--file 指定非 RAW 檔應該失敗"
    fi
    [[ "$output" = *"--file 必須是 RAW 目錄內的 .ARW 或 .RAW 檔名"* ]] || fail "未回報 --file 副檔名錯誤：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --open-psd --file 20260815_IMG0001.ARW "專案" 2>&1); then
        fail "開啟 PSD 時 --file 指定 RAW 檔應該失敗"
    fi
    [[ "$output" = *"--open-psd 的 --file 必須是 PSD 目錄內的 .psd 檔名"* ]] || fail "未回報開啟 PSD 的 --file 副檔名錯誤：$output"

    # 輸出 IG、FB 沒有 PSD 時要從 RAW 建立 PSD，--file 是 RAW 檔名；輸出 PSD 時 --file 也必須是 RAW
    if output=$(/bin/bash "$ROOT/afterraw.sh" --ig --fb --file 20260815_IMG0001.psd "專案" 2>&1); then
        fail "輸出 IG／FB 時 --file 指定 PSD 檔應該失敗"
    fi
    [[ "$output" = *"--file 必須是 RAW 目錄內的 .ARW 或 .RAW 檔名"* ]] || fail "未回報輸出 IG／FB 的 --file 副檔名錯誤：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --fb --file 20260815_IMG0001.ARW "/nonexistent/專案" 2>&1); then
        fail "不存在的專案應該失敗"
    fi
    [[ "$output" = *"找不到資料夾"* ]] || fail "輸出 FB 搭配 RAW 檔名應通過參數檢查：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --make-psd --file 20260815_IMG0001.psd "專案" 2>&1); then
        fail "輸出 PSD 時 --file 指定 PSD 檔應該失敗"
    fi
    [[ "$output" = *"--file 必須是 RAW 目錄內的 .ARW 或 .RAW 檔名"* ]] || fail "未回報輸出 PSD 的 --file 副檔名錯誤：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --make-psd --file 20260815_IMG0001.ARW --file 20260815_IMG0002.ARW "/nonexistent/專案" 2>&1); then
        fail "找不到專案資料夾應該失敗"
    fi
    [[ "$output" = *"找不到資料夾"* ]] || fail "輸出 PSD 搭配 RAW 檔名應通過參數檢查：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --pre --make-psd "專案" 2>&1); then
        fail "--pre 搭配 --make-psd 應該失敗"
    fi
    [[ "$output" = *"--pre 是獨立前置模式"* ]] || fail "未回報 --pre 與 --make-psd 衝突：$output"

    if output=$(/bin/bash "$ROOT/afterraw.sh" --open-psd --make-psd "專案" 2>&1); then
        fail "--open-psd 搭配 --make-psd 應該失敗"
    fi
    [[ "$output" = *"--open-psd 是獨立開啟模式"* ]] || fail "未回報 --open-psd 與 --make-psd 衝突：$output"
}

test_afterraw_split_existing_psd() {
    local functions
    local dir="$TEST_ROOT/split_psd"
    local result

    functions=$(sed -n '/^existing_psd_for_raw() {/,/^}/p;/^split_raw_by_existing_psd() {/,/^}/p' "$ROOT/afterraw.sh")
    [ -n "$functions" ] || fail "找不到 split_raw_by_existing_psd"

    mkdir -p "$dir/RAW" "$dir/PSD"
    touch "$dir/RAW/a.ARW" "$dir/RAW/b.ARW" "$dir/PSD/a.psd" "$dir/PSD/c.psd" "$dir/PSD/note.txt"

    split() {
        TARGET_DIR="$dir" REUSE_EXISTING_PSD="$1" FILE_SPECIFIED="$2" DATE_PREFIX="" /bin/bash -c "$functions"'
RAW_FILES_FOUND=("$TARGET_DIR/RAW/a.ARW" "$TARGET_DIR/RAW/b.ARW")
split_raw_by_existing_psd > /dev/null
printf "reuse=%s|build=%s\n" "$(for f in "${REUSE_PSD_FILES[@]}"; do basename "$f"; done | sort | tr "\n" ,)" \
    "$(for f in "${BUILD_RAW_FILES[@]}"; do basename "$f"; done | tr "\n" ,)"'
    }

    # 只輸出 IG／FB：a 已有 PSD 直接沿用，b 沒有 PSD 要從 RAW 建立，c 的 RAW 已不在，不輸出
    result=$(split true false)
    [ "$result" = "reuse=a.psd,|build=b.ARW," ] || fail "只輸出 IG／FB 時應沿用已有 PSD、缺少的從 RAW 建立，RAW 已不在的 PSD 不輸出：${result}"

    # 指定檔名時結果相同
    result=$(split true true)
    [ "$result" = "reuse=a.psd,|build=b.ARW," ] || fail "指定檔名時不應加入其他 PSD：${result}"

    # 輸出PSD 系列一律從 RAW 重新產生
    result=$(split false false)
    [ "$result" = "reuse=|build=a.ARW,b.ARW," ] || fail "輸出PSD 時應全部從 RAW 建立：${result}"
}

# 清除 RAW 已不在的輸出檔：直接測試清除函式
test_afterraw_cleanup_outputs_without_raw() {
    local functions
    local dir="$TEST_ROOT/cleanup_outputs"
    local output
    local name

    functions=$(sed -n '/^collect_all_raw_basenames() {/,/^}/p;/^raw_basename_exists() {/,/^}/p;/^cleanup_output_dir_without_raw() {/,/^}/p;/^cleanup_outputs_without_raw() {/,/^}/p' "$ROOT/afterraw.sh")
    [[ "$functions" = *"cleanup_outputs_without_raw() {"* ]] || fail "找不到 cleanup_outputs_without_raw"

    cleanup() {
        TARGET_DIR="$1" RAW_DIR="$1/RAW" /bin/bash -c "$functions"'
cleanup_outputs_without_raw'
    }

    mkdir -p "$dir/RAW" "$dir/PSD" "$dir/IG" "$dir/FB"
    # a、b 的 RAW 還在（b 是 .raw 小寫副檔名）；gone、a2、[x] 的 RAW 已不在
    touch "$dir/RAW/a.ARW" "$dir/RAW/a.xmp" "$dir/RAW/b.raw" "$dir/RAW/sidecar_only.xmp" "$dir/RAW/x.ARW"
    touch "$dir/PSD/a.psd" "$dir/PSD/b.PSD" "$dir/PSD/gone.psd" "$dir/PSD/a2.psd" "$dir/PSD/sidecar_only.psd" "$dir/PSD/note.txt"
    touch "$dir/IG/a.jpg" "$dir/IG/b.JPG" "$dir/IG/gone.jpg" "$dir/IG/gone 2.jpeg" "$dir/IG/[x].jpg" "$dir/IG/keep.png"
    touch "$dir/FB/a.jpg" "$dir/FB/gone.jpg" "$dir/FB/a.b.jpg"
    mkdir -p "$dir/IG/gone.jpg.d"

    output=$(cleanup "$dir" 2>&1) || fail "清除 RAW 已不在的輸出檔失敗：$output"

    for name in PSD/a.psd PSD/b.PSD PSD/note.txt IG/a.jpg IG/b.JPG IG/keep.png FB/a.jpg \
        RAW/a.ARW RAW/a.xmp RAW/b.raw RAW/sidecar_only.xmp RAW/x.ARW; do
        expect_file "$dir/$name"
    done
    expect_dir "$dir/IG/gone.jpg.d"
    for name in PSD/gone.psd PSD/a2.psd PSD/sidecar_only.psd IG/gone.jpg "IG/gone 2.jpeg" "IG/[x].jpg" FB/gone.jpg FB/a.b.jpg; do
        [ ! -e "$dir/$name" ] || fail "RAW 已不在的輸出檔未清除：${name}"
    done
    [[ "$output" = *"已刪除 RAW 已不在的 PSD 檔案：gone.psd"* ]] || fail "未列出已刪除的 PSD：$output"
    [[ "$output" = *"已刪除 RAW 已不在的 IG 檔案：gone.jpg"* ]] || fail "未列出已刪除的 IG JPG：$output"
    [[ "$output" = *"已刪除 RAW 已不在的 FB 檔案：gone.jpg"* ]] || fail "未列出已刪除的 FB JPG：$output"

    # 再執行一次沒有東西可刪
    output=$(cleanup "$dir" 2>&1) || fail "第二次清除失敗：$output"
    [[ "$output" != *"已刪除"* ]] || fail "第二次清除不應再刪除檔案：$output"

    # 沒有 IG、FB 目錄時照常完成
    rm -rf "$dir/IG" "$dir/FB"
    output=$(cleanup "$dir" 2>&1) || fail "缺少輸出目錄時清除失敗：$output"

    # RAW 目錄內一個 RAW 都沒有時不刪除任何輸出檔
    dir="$TEST_ROOT/cleanup_outputs_empty"
    mkdir -p "$dir/RAW" "$dir/PSD" "$dir/IG" "$dir/FB"
    touch "$dir/RAW/a.xmp" "$dir/PSD/a.psd" "$dir/IG/a.jpg" "$dir/FB/a.jpg"
    output=$(cleanup "$dir" 2>&1) || fail "RAW 目錄沒有 RAW 時清除失敗：$output"
    expect_file "$dir/PSD/a.psd"
    expect_file "$dir/IG/a.jpg"
    expect_file "$dir/FB/a.jpg"
    [[ "$output" = *"不清除 PSD、IG、FB 的輸出檔"* ]] || fail "RAW 目錄沒有 RAW 時未說明不清除：$output"
}

# 五種輸出不論指定檔名、指定日期或全部，都會清除 RAW 已不在的 PSD、IG、FB 輸出檔；
# 前置作業、載入 RAW 不清除。以改寫基礎路徑、略過 Photoshop 檢查的 afterraw.sh 副本執行到清除為止
# （RAW 沒有 .xmp／.acr，因此不會進到 Photoshop）。
test_afterraw_output_modes_cleanup() {
    local dir="$TEST_ROOT/output_modes"
    local base="$dir/base"
    local project
    local output
    local mode
    local scope
    local name
    local case_index=0
    local -a args

    mkdir -p "$dir/bin" "$base"
    sed -e "s|^BASE_DIR=.*|BASE_DIR=\"$base\"|" -e 's/^select_photoshop_app || exit 1$/:/' \
        "$ROOT/afterraw.sh" > "$dir/afterraw.sh"
    cp "$ROOT/cloud_offline.sh" "$dir/cloud_offline.sh"
    grep -q "^BASE_DIR=\"$base\"$" "$dir/afterraw.sh" || fail "測試用 afterraw.sh 未改寫基礎路徑"
    ! grep -q '^select_photoshop_app || exit 1$' "$dir/afterraw.sh" || fail "測試用 afterraw.sh 未略過 Photoshop 檢查"
    printf '#!/bin/bash\nexit 0\n' > "$dir/bin/exiftool"
    chmod +x "$dir/bin/exiftool"

    make_project() {
        project="case_$1"
        mkdir -p "$base/$project/RAW" "$base/$project/PSD" "$base/$project/IG" "$base/$project/FB"
        touch "$base/$project/RAW/20260815_A.ARW" "$base/$project/RAW/20260816_B.ARW"
        touch "$base/$project/PSD/20260815_GONE.psd" "$base/$project/IG/20260815_GONE.jpg" "$base/$project/FB/20260815_GONE.jpg"
        touch "$base/$project/PSD/20260816_GONE.psd" "$base/$project/IG/20260816_GONE.jpg" "$base/$project/FB/20260816_GONE.jpg"
        touch "$base/$project/IG/20260816_B.jpg" "$base/$project/FB/20260816_B.jpg"
    }

    for mode in "" "--make-psd" "--ig --fb" "--ig" "--fb"; do
        for scope in "" "--file 20260815_A.ARW" "--date 20260815"; do
            case_index=$((case_index + 1))
            make_project "$case_index"
            # shellcheck disable=SC2206
            args=($mode $scope "$project")
            output=$(PATH="$dir/bin:$PATH" /bin/bash "$dir/afterraw.sh" "${args[@]}" 2>&1) \
                || fail "輸出（${mode:-PSD+IG+FB} ${scope:-全部}）執行失敗：$output"
            for name in PSD/20260815_GONE.psd IG/20260815_GONE.jpg FB/20260815_GONE.jpg \
                PSD/20260816_GONE.psd IG/20260816_GONE.jpg FB/20260816_GONE.jpg; do
                [ ! -e "$base/$project/$name" ] \
                    || fail "輸出（${mode:-PSD+IG+FB} ${scope:-全部}）未清除 RAW 已不在的 ${name}：$output"
            done
            expect_file "$base/$project/IG/20260816_B.jpg"
            expect_file "$base/$project/FB/20260816_B.jpg"
            expect_file "$base/$project/RAW/20260815_A.ARW"
            expect_file "$base/$project/RAW/20260816_B.ARW"
        done
    done

    # 載入 RAW 不是輸出，不清除輸出檔（開啟 Photoshop 失敗不影響這項檢查）
    case_index=$((case_index + 1))
    make_project "$case_index"
    output=$(PATH="$dir/bin:$PATH" /bin/bash "$dir/afterraw.sh" --load-raw --file 20260815_A.ARW "$project" 2>&1)
    expect_file "$base/$project/PSD/20260815_GONE.psd"
    expect_file "$base/$project/IG/20260815_GONE.jpg"
    expect_file "$base/$project/FB/20260815_GONE.jpg"
    [[ "$output" != *"RAW 已不在"* ]] || fail "載入 RAW 不應清除輸出檔：$output"

    # RAW 目錄沒有任何 RAW 時，輸出不清除輸出檔，也不輸出
    case_index=$((case_index + 1))
    make_project "$case_index"
    rm -f "$base/$project/RAW/"*.ARW
    output=$(PATH="$dir/bin:$PATH" /bin/bash "$dir/afterraw.sh" --ig --fb "$project" 2>&1) \
        || fail "RAW 目錄沒有 RAW 時輸出應正常結束：$output"
    expect_file "$base/$project/PSD/20260815_GONE.psd"
    expect_file "$base/$project/IG/20260815_GONE.jpg"
    expect_file "$base/$project/FB/20260815_GONE.jpg"
    [[ "$output" = *"沒有找到 .ARW 或 .RAW 檔案"* ]] || fail "RAW 目錄沒有 RAW 時未說明：$output"
}

# 「[不輸出]」圖層（IG 靜音圖示位置參考）放在智慧型物件內容裡；輸出 IG、FB 前都要隱藏，PSD 內維持顯示
test_afterraw_no_export_layers() {
    local functions
    local js
    local line_hide
    local line_save_ig
    local line_save_fb
    local line_add
    local line_save_psd
    local line_hide_so
    local line_center
    local line_remove
    local line_no_so
    local base_const
    local jsx_const
    local name

    # build_output_js 內的 JavaScript 有行首的 }，所以以下一段的註解當結尾，不能用 /^}/
    functions=$(sed -n '/^js_quote() {/,/^}/p;/^build_output_js() {/,/^# 依 JOB_PSD_FILES/p' "$ROOT/afterraw.sh")
    [ -n "$functions" ] || fail "找不到 build_output_js"

    build_js() {
        DO_FB="$1" DO_IG="$2" RAW_FILE_FOR_TEST="$3" /bin/bash -c "$functions"'
build_output_js "/tmp/a.psd" "$RAW_FILE_FOR_TEST" "/tmp/fb.jpg" "/tmp/ig.jpg"'
    }
    line_of() {
        printf '%s\n' "$2" | sed 's/^[[:space:]]*//' | grep -n -F -x -- "$1" | head -1 | cut -d: -f1
    }

    # 只輸出 IG、沿用現有 PSD：先隱藏智慧型物件內的圖層並存回，再隱藏外層，最後才存成 JPG；不存回 PSD
    js=$(build_js false true "")
    line_hide_so=$(line_of 'hideNoExportLayers(igSmartDoc);' "$js")
    line_hide=$(line_of 'hideNoExportLayers(doc);' "$js")
    line_save_ig=$(line_of 'saveJpgOverwrite(doc, igOutput);' "$js")
    [ -n "$line_hide_so" ] || fail "輸出 IG 前未隱藏智慧型物件內的「[不輸出]」圖層"
    [ -n "$line_hide" ] || fail "輸出 IG 前未隱藏外層的「[不輸出]」圖層"
    [ -n "$line_save_ig" ] || fail "找不到 IG 存檔指令"
    [ "$line_hide_so" -lt "$line_save_ig" ] || fail "智慧型物件內的「[不輸出]」圖層必須在 IG 存成 JPG 之前隱藏"
    [ "$line_hide" -lt "$line_save_ig" ] || fail "「[不輸出]」圖層必須在 IG 存成 JPG 之前隱藏"
    [[ "$js" == *"var noExportPrefix = '[不輸出]';"* ]] || fail "找不到「[不輸出]」圖層前綴"
    [ -z "$(line_of 'doc.save();' "$js")" ] || fail "只從現有 PSD 輸出時不應存回 PSD"
    [ -z "$(line_of 'addIgMuteGuide(doc, smartLayer);' "$js")" ] || fail "沒有 RAW 時不應重新加入參考圖層"
    [[ "$js" == *"doc.close(SaveOptions.DONOTSAVECHANGES);"* ]] || fail "輸出後不應存回 PSD（隱藏不能影響 PSD）"

    # 只輸出 FB：FB 是智慧型物件內容，在內容文件裡隱藏後才存成 JPG
    js=$(build_js true false "")
    line_hide=$(line_of 'hideNoExportLayers(fbDoc);' "$js")
    line_save_fb=$(line_of 'saveJpgOverwrite(fbDoc, fbOutput);' "$js")
    [ -n "$line_hide" ] && [ -n "$line_save_fb" ] || fail "輸出 FB 前未隱藏「[不輸出]」圖層"
    [ "$line_hide" -lt "$line_save_fb" ] || fail "「[不輸出]」圖層必須在 FB 存成 JPG 之前隱藏"
    [ -z "$(line_of 'hideNoExportLayers(doc);' "$js")" ] || fail "輸出 FB 時不需要隱藏外層圖層"

    # 從 RAW 建立 PSD：置中之後才在智慧型物件內加入參考圖層，且在存 PSD 之前；隱藏在存 PSD 之後（PSD 內要維持顯示）
    js=$(build_js false true "/tmp/a.ARW")
    line_add=$(line_of 'addIgMuteGuide(doc, smartLayer);' "$js")
    line_save_psd=$(line_of 'doc.save();' "$js")
    line_hide_so=$(line_of 'hideNoExportLayers(igSmartDoc);' "$js")
    line_center=$(line_of 'smartLayer.translate(doc.width.as('"'"'px'"'"') / 2 - layerCenterX, doc.height.as('"'"'px'"'"') / 2 - layerCenterY);' "$js")
    [ -n "$line_add" ] && [ -n "$line_save_psd" ] || fail "建立 PSD 時未在智慧型物件內加入參考圖層"
    [ -n "$line_center" ] && [ "$line_center" -lt "$line_add" ] || fail "必須先把智慧型物件置中，再算參考圖層的位置"
    [ "$line_add" -lt "$line_save_psd" ] || fail "參考圖層必須在存 PSD 之前加入"
    [ "$line_save_psd" -lt "$line_hide_so" ] || fail "隱藏參考圖層必須在存 PSD 之後（PSD 內要維持顯示）"

    # 產生的 JavaScript 與補救指令碼語法正確
    if command -v node > /dev/null 2>&1; then
        printf '%s\n' "$js" > "$TEST_ROOT/output_js_check.js"
        node --check "$TEST_ROOT/output_js_check.js" || fail "輸出用的 Photoshop JavaScript 語法錯誤"
        tail -n +2 "$ROOT/tools/add_ig_mute_guide.jsx" > "$TEST_ROOT/add_ig_mute_guide_check.js"
        node --check "$TEST_ROOT/add_ig_mute_guide_check.js" || fail "add_ig_mute_guide.jsx 語法錯誤"
        tail -n +2 "$ROOT/tools/fix_ig_canvas_3x4.jsx" > "$TEST_ROOT/fix_ig_canvas_3x4_check.js"
        node --check "$TEST_ROOT/fix_ig_canvas_3x4_check.js" || fail "fix_ig_canvas_3x4.jsx 語法錯誤"
    fi

    # 以 Photoshop 物件模擬器實際執行產生的 JavaScript 與底版補救指令碼
    # （模擬器只驗證邏輯與順序，不能取代 Photoshop 實機驗證）
    if command -v node > /dev/null 2>&1; then
        build_js true true "/tmp/a.ARW" > "$TEST_ROOT/sim_create.js"
        build_js true true "" > "$TEST_ROOT/sim_existing.js"
        build_js false true "" > "$TEST_ROOT/sim_noso.js"
        for name in create existing noso; do
            node "$ROOT/tests/photoshop_sim.js" "$TEST_ROOT/sim_${name}.js" "$name" > "$TEST_ROOT/sim_${name}.out" 2>&1 \
                || fail "Photoshop 模擬（${name}）未通過：$(grep -m1 -E 'Error|錯誤|不' "$TEST_ROOT/sim_${name}.out")"
        done
        node "$ROOT/tests/fix_ig_canvas_3x4_sim.js" > "$TEST_ROOT/sim_fix_canvas.out" 2>&1 \
            || fail "fix_ig_canvas_3x4.jsx 模擬未通過：$(grep -m1 -E 'Error|錯誤|不|Assertion' "$TEST_ROOT/sim_fix_canvas.out")"
    fi

    # afterraw.sh 與補救指令碼的位置數值必須一致，否則新舊 PSD 的參考圓形會對不上
    for name in "igMuteBaseWidth:BASE_WIDTH" "igMuteDiameter:DIAMETER" "igMuteRightMargin:RIGHT_MARGIN" "igMuteBottomMargin:BOTTOM_MARGIN"; do
        base_const=$(sed -n "s/^var ${name%%:*} = \\([0-9]*\\);\$/\\1/p" "$ROOT/afterraw.sh")
        jsx_const=$(sed -n "s/^ *var ${name##*:} = \\([0-9]*\\);.*\$/\\1/p" "$ROOT/tools/add_ig_mute_guide.jsx")
        [ -n "$base_const" ] && [ "$base_const" = "$jsx_const" ] \
            || fail "${name%%:*} 與 tools/add_ig_mute_guide.jsx 的 ${name##*:} 不一致（${base_const} vs ${jsx_const}）"
    done
    grep -q "var LAYER_NAME = PREFIX + ' IG靜音圖示';" "$ROOT/tools/add_ig_mute_guide.jsx" \
        && grep -q "var PREFIX = '\[不輸出\]';" "$ROOT/tools/add_ig_mute_guide.jsx" \
        || fail "add_ig_mute_guide.jsx 的圖層名稱必須以「[不輸出]」開頭"

    # 刪除外層舊圖層與有沒有智慧型物件無關：清除必須在「找不到智慧型物件就結束」之前執行
    line_remove=$(grep -n -F 'doc.artLayers[i].remove();' "$ROOT/tools/add_ig_mute_guide.jsx" | head -1 | cut -d: -f1)
    line_no_so=$(grep -n -F 'if (soLayer == null) {' "$ROOT/tools/add_ig_mute_guide.jsx" | head -1 | cut -d: -f1)
    [ -n "$line_remove" ] && [ -n "$line_no_so" ] && [ "$line_remove" -lt "$line_no_so" ] \
        || fail "add_ig_mute_guide.jsx 必須在檢查智慧型物件之前，先刪除外層舊圖層"
}

test_afterraw_denoise_target() {
    local functions
    local result

    functions=$(sed -n '/^pick_camera_raw_denoise_target() {/,/^}/p' "$ROOT/afterraw.sh")
    [ -n "$functions" ] || fail "找不到 pick_camera_raw_denoise_target"

    pick() {
        CAMERA_RAW_DENOISE_CHECKBOX_LEFT_OFFSET=13 CAMERA_RAW_DENOISE_TEXT_MAX_WIDTH=46 /bin/bash -c "$functions"'
pick_camera_raw_denoise_target "$1" "$2" "$3"' _ "$1" "$2" "$3"
    }

    # 「細部」展開：點「去除雜色」文字左側的勾選框
    result=$(pick $'1300\t922\t30\t18\t細部\n1412\t960\t43\t18\t去除雜色\n1412\t1003\t60\t18\tRaw 細部' 1728 1117)
    [ "$result" = "check 1399 969 text" ] || fail "細部展開時應點擊去除雜色勾選框：${result}"

    # 辨識框把勾選框一起框進去（使用者影片：點到勾選框左邊）：以右緣推回文字左緣，仍點在勾選框內
    result=$(pick $'1393\t840\t62\t18\t去除雜色' 1728 1117)
    [ "$result" = "check 1396 849 text" ] || fail "辨識框包含勾選框時不應往左偏：${result}"

    # 截圖像素找到勾選框：直接點方框中心，不管文字框左緣在哪
    result=$(pick $'1393\t840\t62\t18\t去除雜色\nCHECKBOX\t1399\t849' 1728 1117)
    [ "$result" = "check 1399 849 box" ] || fail "找到勾選框時應點方框中心：${result}"

    # 左半部的方框不算
    result=$(pick $'1412\t840\t43\t18\t去除雜色\nCHECKBOX\t300\t849' 1728 1117)
    [ "$result" = "check 1399 849 text" ] || fail "左半部的方框不應採用：${result}"

    # 「細部」收合（使用者影片中的狀態）：先點標題展開，不可點到其他位置
    result=$(pick $'1300\t925\t30\t18\t> 細部\n1300\t965\t30\t18\t光學' 1728 1117)
    [ "$result" = "expand 1315 934" ] || fail "細部收合時應點擊標題展開：${result}"

    # 「細部」標題在面板底部、下方內容看不到：捲動而不是點標題（避免把展開的面板收合）
    result=$(pick $'1300\t1000\t30\t18\t細部' 1728 1117)
    [ "$result" = "scroll" ] || fail "細部在底部時應捲動：${result}"

    # 「去除雜色」被底部按鈕列遮住：捲動
    result=$(pick $'1412\t1050\t60\t18\t去除雜色' 1728 1117)
    [ "$result" = "scroll" ] || fail "去除雜色在底部時應捲動：${result}"

    # 左半部（影像或底片列）的文字不算
    result=$(pick $'200\t500\t60\t18\t去除雜色' 1728 1117)
    [ "$result" = "none" ] || fail "左半部文字不應採用：${result}"

    result=$(pick '' 1728 1117)
    [ "$result" = "none" ] || fail "沒有辨識結果時應回傳 none：${result}"
}

test_multi_select() {
    if ! command -v python3 > /dev/null 2>&1; then
        printf '略過多選清單按鍵測試：找不到 python3\n'
        return 0
    fi

    python3 - "$ROOT/multi_select.sh" "$TEST_ROOT/multi_select.out" <<'PY' || fail "多選清單按鍵測試未通過"
import os, pty, select, sys, time

script, out_path = sys.argv[1], sys.argv[2]


def drain(fd, seconds):
    end = time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([fd], [], [], 0.02)
        if ready:
            try:
                os.read(fd, 4096)
            except OSError:
                return


def run(keys, options, height="15", flags=()):
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["OUT"] = out_path
        os.environ["KAIROS_MULTI_SELECT_HEIGHT"] = height
        os.execv("/bin/bash", ["/bin/bash", "-c", 'exec /bin/bash "$0" "$@" > "$OUT"', script] + list(flags) + ["標題"] + options)
    drain(fd, 0.5)
    for key in keys:
        os.write(fd, key)
        drain(fd, 0.3)
    end = time.time() + 3
    while time.time() < end:
        done, raw = os.waitpid(pid, os.WNOHANG)
        if done:
            with open(out_path) as output:
                return raw >> 8, output.read()
        drain(fd, 0.05)
    os.kill(pid, 9)
    os.waitpid(pid, 0)
    return "timeout", ""


DOWN, UP, ENTER, ESC, SPACE = b"\x1b[B", b"\x1b[A", b"\r", b"\x1b", b" "
cases = [
    ("沒有勾選就按 Enter 選定游標項目", [DOWN, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "甲.ARW\n")),
    ("空白鍵勾選多個項目", [SPACE, DOWN, DOWN, SPACE, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "全部\n乙.ARW\n")),
    ("再按一次空白鍵取消勾選", [SPACE, SPACE, DOWN, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "甲.ARW\n")),
    ("向上移動循環到最後一項", [UP, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "乙.ARW\n")),
    ("清單超過高度時捲動", [DOWN, DOWN, DOWN, ENTER], ["a", "b", "c", "d", "e"], "2", (0, "d\n")),
    ("Esc 返回", [ESC], ["a", "b"], "15", (1, "")),
    ("互斥模式勾選全部會取消其他勾選", [DOWN, SPACE, DOWN, SPACE, UP, UP, SPACE, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "全部\n"), ["--exclusive-first"]),
    ("互斥模式勾選檔名會取消全部", [SPACE, DOWN, SPACE, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "甲.ARW\n"), ["--exclusive-first"]),
    ("互斥模式取消勾選不影響其他項目", [DOWN, SPACE, DOWN, SPACE, SPACE, ENTER], ["全部", "甲.ARW", "乙.ARW"], "15", (0, "甲.ARW\n"), ["--exclusive-first"]),
    ("Ctrl+C 中止", [b"\x03"], ["a", "b"], "15", (130, "")),
]
failed = False
for name, keys, options, height, expected, *flags in cases:
    actual = run(keys, options, height, flags[0] if flags else ())
    if actual != expected:
        failed = True
        print(f"多選清單：{name}，預期 {expected!r}，實際 {actual!r}")
sys.exit(1 if failed else 0)
PY
}

test_search_select() {
    if ! command -v python3 > /dev/null 2>&1; then
        printf '略過搜尋清單按鍵測試：找不到 python3\n'
        return 0
    fi

    python3 - "$ROOT/search_select.sh" "$TEST_ROOT/search_select.out" <<'PY' || fail "搜尋清單按鍵測試未通過"
import os, pty, select, sys, time

script, out_path = sys.argv[1], sys.argv[2]


def drain(fd, seconds):
    end = time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([fd], [], [], 0.02)
        if ready:
            try:
                os.read(fd, 4096)
            except OSError:
                return


def run(keys, options, height="15"):
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["OUT"] = out_path
        os.environ["KAIROS_SEARCH_SELECT_HEIGHT"] = height
        os.execv("/bin/bash", ["/bin/bash", "-c", 'exec /bin/bash "$0" "$@" > "$OUT"', script, "標題"] + options)
    drain(fd, 0.5)
    for key in keys:
        os.write(fd, key)
        drain(fd, 0.3)
    end = time.time() + 3
    while time.time() < end:
        done, raw = os.waitpid(pid, os.WNOHANG)
        if done:
            with open(out_path) as output:
                return raw >> 8, output.read()
        drain(fd, 0.05)
    os.kill(pid, 9)
    os.waitpid(pid, 0)
    return "timeout", ""


DOWN, UP, ENTER, ESC, BACKSPACE = b"\x1b[B", b"\x1b[A", b"\r", b"\x1b", b"\x7f"
PROJECTS = ["石屋 2026", "Stone House", "New Project", "海邊石頭"]
cases = [
    ("沒有輸入就按 Enter 選定第一項", [ENTER], PROJECTS, "15", (0, "石屋 2026\n")),
    ("上下鍵移動", [DOWN, DOWN, ENTER], PROJECTS, "15", (0, "New Project\n")),
    ("向上移動循環到最後一項", [UP, ENTER], PROJECTS, "15", (0, "海邊石頭\n")),
    ("英文搜尋不分大小寫", [b"s", b"T", b"o", ENTER], PROJECTS, "15", (0, "Stone House\n")),
    ("中文搜尋", ["石".encode(), DOWN, ENTER], PROJECTS, "15", (0, "海邊石頭\n")),
    ("一次送出多個中文字", ["海邊".encode(), ENTER], PROJECTS, "15", (0, "海邊石頭\n")),
    ("多個關鍵字必須全部符合", ["石 2026".encode(), ENTER], PROJECTS, "15", (0, "石屋 2026\n")),
    ("Backspace 刪除一個中文字", ["屋".encode(), BACKSPACE, "頭".encode(), ENTER], PROJECTS, "15", (0, "海邊石頭\n")),
    ("沒有符合時按 Enter 不選定", [b"zzz", ENTER, BACKSPACE * 3, b"new", ENTER], PROJECTS, "15", (0, "New Project\n")),
    ("清單超過高度時捲動", [DOWN, DOWN, DOWN, ENTER], ["a", "b", "c", "d", "e"], "2", (0, "d\n")),
    ("Delete 鍵不會輸入文字", [b"\x1b[3~", b"new", ENTER], PROJECTS, "15", (0, "New Project\n")),
    ("j、k 是搜尋文字", [b"k", ENTER], ["j1", "k1"], "15", (0, "k1\n")),
    ("輸入搜尋後 Esc 直接返回", [b"st", ESC], PROJECTS, "15", (1, "")),
    ("Esc 返回", [ESC], PROJECTS, "15", (1, "")),
    ("Ctrl+C 中止", [b"\x03"], PROJECTS, "15", (130, "")),
]
failed = False
for name, keys, options, height, expected in cases:
    actual = run(keys, options, height)
    if actual != expected:
        failed = True
        print(f"搜尋清單：{name}，預期 {expected!r}，實際 {actual!r}")
sys.exit(1 if failed else 0)
PY
}

test_cloud_offline() {
    local dir="$TEST_ROOT/offline"
    local mock_bin="$dir/bin"
    local output

    mkdir -p "$mock_bin"

    # 以檔案旁的標記檔模擬狀態：.placeholder 為 Dropbox 佔位檔（大小 0、帶 com.dropbox.placeholder 屬性），
    # .dataless 為帶 dataless 旗標的檔案，.sparse 為大小 100 但區塊數 0，.empty 為單純 0 位元組
    cat > "$mock_bin/stat" <<'MOCK'
#!/bin/bash
file="${@: -1}"
if [ -e "${file}.placeholder" ] || [ -e "${file}.empty" ]; then
    echo "- 0 0"
elif [ -e "${file}.dataless" ]; then
    echo "dataless 100 0"
elif [ -e "${file}.sparse" ]; then
    echo "- 100 0"
else
    echo "- 100 8"
fi
MOCK
    cat > "$mock_bin/xattr" <<'MOCK'
#!/bin/bash
[ "$1" = "-p" ] && [ "$2" = "com.dropbox.placeholder" ] && [ -e "${3}.placeholder" ]
MOCK
    # open -g -a Dropbox 檔案：模擬 Dropbox 下載完成，佔位標記消失
    cat > "$mock_bin/open" <<'MOCK'
#!/bin/bash
[ -n "${MOCK_NO_DOWNLOAD:-}" ] || { rm -f "${4}.placeholder"; : > "$MOCK_RUNNING_DIR/launched.Preview"; : > "$MOCK_RUNNING_DIR/launched.Photos"; }
MOCK
    # cat 讀取 dataless 或區塊數為 0 的檔案後，標記消失
    cat > "$mock_bin/cat" <<'MOCK'
#!/bin/bash
rm -f "${2}.dataless" "${2}.sparse"
MOCK
    # pgrep：檔案 $dir/running.<app> 存在代表該 app 開著；osascript、killall 只記錄呼叫
    cat > "$mock_bin/pgrep" <<'MOCK'
#!/bin/bash
[ -e "$MOCK_RUNNING_DIR/running.${2}" ] || [ -e "$MOCK_RUNNING_DIR/launched.${2}" ]
MOCK
    # osascript -e 指令：記錄指令；osascript - 讀入關閉對話框的 AppleScript：記錄呼叫，並回報 $MOCK_DIALOGS 個對話框已關閉（只回報一次）
    cat > "$mock_bin/osascript" <<'MOCK'
#!/bin/bash
if [ "$1" = "-" ]; then
    grep -q "Choose Application" || exit 1
    echo "dismiss $2 $3" >> "$MOCK_RUNNING_DIR/dismiss.log"
    if [ -n "${MOCK_DIALOGS:-}" ] && [ ! -e "$MOCK_RUNNING_DIR/dialogs.closed" ]; then
        : > "$MOCK_RUNNING_DIR/dialogs.closed"
        echo "$MOCK_DIALOGS"
    else
        echo 0
    fi
    exit 0
fi
echo "$2" >> "$MOCK_RUNNING_DIR/osascript.log"
MOCK
    cat > "$mock_bin/killall" <<'MOCK'
#!/bin/bash
echo "$1" >> "$MOCK_RUNNING_DIR/killall.log"
MOCK
    chmod +x "$mock_bin/stat" "$mock_bin/xattr" "$mock_bin/open" "$mock_bin/cat" \
        "$mock_bin/pgrep" "$mock_bin/osascript" "$mock_bin/killall"

    run_offline() {
        MOCK_RUNNING_DIR="$dir" KAIROS_OFFLINE_CLEANUP_WAIT_SECONDS=0 \
            KAIROS_PGREP_BIN="$mock_bin/pgrep" KAIROS_OSASCRIPT_BIN="$mock_bin/osascript" KAIROS_KILLALL_BIN="$mock_bin/killall" \
            KAIROS_STAT_BIN="$mock_bin/stat" KAIROS_XATTR_BIN="$mock_bin/xattr" KAIROS_OPEN_BIN="$mock_bin/open" \
            PATH="$mock_bin:$PATH" /bin/bash -c 'source "$1"; shift; make_available_offline "$@"' _ \
            "$ROOT/cloud_offline.sh" "$@" 2>&1
    }

    : > "$dir/本機.ARW"
    output=$(run_offline "$dir/本機.ARW") || fail "本機檔案不應失敗：$output"
    [[ "$output" = *"皆已在本機"* ]] || fail "未回報檔案皆已在本機：$output"
    [ ! -e "$dir/killall.log" ] || fail "沒有下載時不應關閉對話框"
    [ ! -e "$dir/dismiss.log" ] || fail "沒有下載時不應尋找對話框"

    : > "$dir/佔位.ARW"
    : > "$dir/佔位.ARW.placeholder"
    output=$(run_offline "$dir/本機.ARW" "$dir/佔位.ARW") || fail "Dropbox 佔位檔下載失敗：$output"
    [[ "$output" = *"下載：佔位.ARW"* ]] || fail "未下載 Dropbox 佔位檔：$output"
    [[ "$output" != *"下載：本機.ARW"* ]] || fail "不應下載已在本機的檔案：$output"
    [[ "$output" = *"已下載 1 個檔案"* ]] || fail "未回報下載數量：$output"
    [ ! -e "$dir/佔位.ARW.placeholder" ] || fail "下載後檔案仍是佔位檔"

    # 下載後被開啟的 app 若原本沒開著就關閉；原本就開著的不動；並關閉「未設定應用程式」對話框
    rm -f "$dir/osascript.log" "$dir/killall.log" "$dir/dismiss.log" "$dir/launched.Preview" "$dir/launched.Photos"
    : > "$dir/佔位.ARW.placeholder"
    : > "$dir/佔位.acr"
    : > "$dir/佔位.acr.placeholder"
    : > "$dir/running.Photos"
    output=$(MOCK_DIALOGS=1 run_offline "$dir/佔位.ARW" "$dir/佔位.acr") || fail "Dropbox 佔位檔下載失敗：$output"
    grep -q "^dismiss 選擇應用程式 取消$" "$dir/dismiss.log" 2>/dev/null \
        || fail "下載後應以按鈕文字尋找「未設定應用程式」對話框：$(cat "$dir/dismiss.log" 2>/dev/null)"
    [[ "$output" = *"已關閉 1 個「未設定應用程式來打開文件」對話框"* ]] || fail "未回報關閉的對話框數量：$output"
    [ "$(cat "$dir/osascript.log" 2>/dev/null)" = 'tell application "Preview" to quit' ] \
        || fail "只應關閉下載前沒開著的 Preview：$(cat "$dir/osascript.log" 2>/dev/null)"
    [ "$(cat "$dir/killall.log" 2>/dev/null)" = "CoreServicesUIAgent" ] || fail "下載後應關閉「未設定應用程式」對話框"
    rm -f "$dir/running.Photos" "$dir/launched.Preview" "$dir/launched.Photos" "$dir/osascript.log" "$dir/killall.log" \
        "$dir/dismiss.log" "$dir/dialogs.closed" "$dir/佔位.acr"

    : > "$dir/線上.ARW"
    : > "$dir/線上.ARW.dataless"
    : > "$dir/稀疏.ARW"
    : > "$dir/稀疏.ARW.sparse"
    output=$(run_offline "$dir/線上.ARW" "$dir/稀疏.ARW") || fail "dataless 或區塊數為 0 的檔案下載失敗：$output"
    [[ "$output" = *"已下載 2 個檔案"* ]] || fail "未下載 dataless 與區塊數為 0 的檔案：$output"
    [[ "$output" = *"從雲端硬碟下載"* ]] || fail "訊息應為雲端硬碟而非 Dropbox：$output"
    [[ "$output" != *"請 Dropbox"* ]] || fail "只有 Google Drive 檔案時不應提到 Dropbox：$output"
    [ ! -e "$dir/killall.log" ] || fail "只有 Google Drive 檔案時不應處理 Dropbox 的對話框"
    [ ! -e "$dir/dismiss.log" ] || fail "只有 Google Drive 檔案時不應尋找 Dropbox 的對話框"
    [ ! -e "$dir/線上.ARW.dataless" ] || fail "讀取後檔案仍標示為 dataless"

    # Dropbox 沒有完成下載：逾時後回報失敗，並提示 Finder 的做法
    : > "$dir/佔位.ARW.placeholder"
    if output=$(MOCK_NO_DOWNLOAD=1 KAIROS_OFFLINE_DOWNLOAD_SECONDS=0 run_offline "$dir/佔位.ARW"); then
        fail "下載未完成時應回傳失敗：$output"
    fi
    [[ "$output" = *"尚未下載完成：佔位.ARW"* ]] || fail "未回報下載未完成的檔案：$output"
    [[ "$output" = *"離線可用"* ]] || fail "未提示在 Finder 設為離線可用：$output"
    rm -f "$dir/佔位.ARW.placeholder"

    # 單純 0 位元組（不是佔位檔）沒有內容；旁邊的 .xmp 不檢查
    : > "$dir/空檔.ARW"
    : > "$dir/空檔.ARW.empty"
    : > "$dir/空檔.xmp"
    : > "$dir/空檔.xmp.empty"
    if output=$(run_offline "$dir/空檔.ARW" "$dir/空檔.xmp" "$dir/本機.ARW"); then
        fail "RAW 為 0 位元組時應回傳失敗：$output"
    fi
    [[ "$output" = *"檔案大小為 0 位元組（沒有內容）：空檔.ARW"* ]] || fail "未回報空檔：$output"
    [[ "$output" != *"空檔.xmp"* ]] || fail "不應把 0 位元組的 .xmp 視為錯誤：$output"
}

test_keep_awake() {
    local dir="$TEST_ROOT/keep_awake"
    local mock_bin="$dir/bin"
    local output
    local status
    local waited
    local wrapper_pid

    mkdir -p "$mock_bin"
    cat > "$mock_bin/sudo" <<'MOCK'
#!/usr/bin/env bash

non_interactive=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        -p) shift 2 ;;
        # sudo -S：從標準輸入讀密碼，與 MOCK_SUDO_PASSWORD 相同才算正確
        -S)
            IFS= read -r password || exit 1
            [ "$password" = "${MOCK_SUDO_PASSWORD:-secret}" ] || exit 1
            shift
            ;;
        -v)
            [ "${MOCK_SUDO_FAIL:-0}" = "1" ] && exit 1
            # sudo -n -v：沒有剛輸入過的密碼時失敗，代表接下來會詢問密碼
            [ "$non_interactive" = true ] && [ "${MOCK_SUDO_CACHED:-0}" != "1" ] && exit 1
            exit 0
            ;;
        -n) non_interactive=true; shift ;;
        *) break ;;
    esac
done
[ "$non_interactive" = true ] || exit 2
exec "$@"
MOCK
    cat > "$mock_bin/pmset" <<'MOCK'
#!/usr/bin/env bash

case "$1" in
    -g) printf ' SleepDisabled\t\t%s\n hibernatemode\t\t3\n' "$(cat "$MOCK_PMSET_STATE")" ;;
    -a) [ "$2" = "disablesleep" ] || exit 2; printf '%s' "$3" > "$MOCK_PMSET_STATE" ;;
    *) exit 2 ;;
esac
MOCK
    cat > "$mock_bin/ascii-input" <<'MOCK'
#!/usr/bin/env bash

printf 'ascii\n' >> "$MOCK_ASCII_LOG"
MOCK
    # 鑰匙圈：密碼存在 MOCK_KEYCHAIN 檔案中，檔案不存在代表鑰匙圈沒有這個項目
    cat > "$mock_bin/security" <<'MOCK'
#!/usr/bin/env bash

command=$1
shift
case "$command" in
    find-generic-password)
        [ -f "$MOCK_KEYCHAIN" ] || exit 44
        cat "$MOCK_KEYCHAIN"
        printf '\n'
        ;;
    add-generic-password)
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -U) shift ;;
                -w) printf '%s' "$2" > "$MOCK_KEYCHAIN"; shift 2 ;;
                *) shift 2 ;;
            esac
        done
        ;;
    delete-generic-password) rm -f "$MOCK_KEYCHAIN" ;;
    *) exit 2 ;;
esac
MOCK
    chmod +x "$mock_bin/sudo" "$mock_bin/pmset" "$mock_bin/ascii-input" "$mock_bin/security"

    # 標準輸入為使用者輸入的密碼
    run_keep_awake() {
        MOCK_PMSET_STATE="$dir/state" KAIROS_SUDO_BIN="$mock_bin/sudo" KAIROS_PMSET_BIN="$mock_bin/pmset" \
            KAIROS_ASCII_INPUT_SCRIPT="$mock_bin/ascii-input" MOCK_ASCII_LOG="$dir/ascii.log" \
            KAIROS_SECURITY_BIN="$mock_bin/security" MOCK_KEYCHAIN="$dir/keychain" \
            KAIROS_CAFFEINATE_BIN="$mock_bin/missing-caffeinate" KAIROS_KEEP_AWAKE_WAIT_SECONDS=3 \
            /bin/bash "$ROOT/keep_awake.sh" "$@" 2>&1
    }

    # 執行期間關閉睡眠，結束後恢復，並傳回指令的結束狀態
    printf '0' > "$dir/state"
    : > "$dir/ascii.log"
    rm -f "$dir/keychain"
    status=0
    output=$(printf 'secret\n' | run_keep_awake /bin/bash -c 'printf "during=%s\n" "$(cat "$1")"; exit 3' child "$dir/state") \
        || status=$?
    [ "$status" -eq 3 ] || fail "防止睡眠程式應傳回指令的結束狀態（實際 ${status}）：$output"
    [[ "$output" = *"during=1"* ]] || fail "執行期間應關閉睡眠：$output"
    [[ "$output" = *"已暫時關閉睡眠"* ]] || fail "未提示已關閉睡眠：$output"
    [ "$(cat "$dir/state")" = 0 ] || fail "結束後應恢復睡眠設定"
    [[ "$output" = *"已恢復原本的睡眠設定"* ]] || fail "未提示已恢復睡眠設定：$output"
    [ "$(cat "$dir/ascii.log")" = "ascii" ] || fail "要求輸入密碼前應切換成英數輸入法"
    [ "$(cat "$dir/keychain" 2> /dev/null)" = "secret" ] || fail "第一次輸入正確密碼後應存入鑰匙圈"
    [[ "$output" = *"已將密碼存入鑰匙圈"* ]] || fail "未提示已將密碼存入鑰匙圈：$output"

    # 鑰匙圈已有正確密碼時不再詢問、不切換輸入法
    printf '0' > "$dir/state"
    : > "$dir/ascii.log"
    output=$(run_keep_awake /bin/bash -c 'printf "during=%s\n" "$(cat "$1")"' child "$dir/state" < /dev/null) \
        || fail "使用鑰匙圈中的密碼時執行失敗：$output"
    [[ "$output" = *"during=1"* ]] || fail "使用鑰匙圈中的密碼時應關閉睡眠：$output"
    [[ "$output" = *"已使用鑰匙圈中的密碼"* ]] || fail "未提示使用鑰匙圈中的密碼：$output"
    [[ "$output" != *"需要輸入電腦的登入密碼"* ]] || fail "鑰匙圈已有密碼時不應要求輸入：$output"
    [ ! -s "$dir/ascii.log" ] || fail "鑰匙圈已有密碼時不應切換輸入法"

    # 鑰匙圈中的密碼不正確（已更改登入密碼）時刪除，重新詢問並存入新密碼
    printf '0' > "$dir/state"
    : > "$dir/ascii.log"
    printf 'old' > "$dir/keychain"
    output=$(printf 'secret\n' | run_keep_awake /bin/true) || fail "鑰匙圈密碼不正確時執行失敗：$output"
    [[ "$output" = *"鑰匙圈中的密碼已不正確"* ]] || fail "未提示鑰匙圈中的密碼不正確：$output"
    [[ "$output" = *"已暫時關閉睡眠"* ]] || fail "重新輸入正確密碼後應關閉睡眠：$output"
    [ "$(cat "$dir/keychain" 2> /dev/null)" = "secret" ] || fail "重新輸入正確密碼後應更新鑰匙圈"
    [ "$(cat "$dir/ascii.log")" = "ascii" ] || fail "重新詢問密碼前應切換成英數輸入法"

    # 輸入錯誤密碼三次後放棄，不存入鑰匙圈，仍執行指令
    printf '0' > "$dir/state"
    rm -f "$dir/keychain"
    output=$(printf 'wrong1\nwrong2\nwrong3\nsecret\n' | run_keep_awake /bin/bash -c 'echo ran') \
        || fail "密碼錯誤時仍應執行指令：$output"
    [[ "$output" = *"密碼不正確，請再試一次"* ]] || fail "密碼錯誤時應提示再試一次：$output"
    [[ "$output" = *"請不要蓋上螢幕"* ]] || fail "密碼錯誤三次後應提示不要蓋上螢幕：$output"
    [[ "$output" = *"ran"* ]] || fail "密碼錯誤時沒有執行指令：$output"
    [ ! -e "$dir/keychain" ] || fail "密碼錯誤時不應存入鑰匙圈"
    [ "$(cat "$dir/state")" = 0 ] || fail "密碼錯誤時不應改動睡眠設定"

    # 沒有輸入密碼直接按 Enter 時不再詢問
    output=$(printf '\nsecret\n' | run_keep_awake /bin/true) || fail "沒有輸入密碼時執行失敗：$output"
    [[ "$output" = *"請不要蓋上螢幕"* ]] || fail "沒有輸入密碼時應提示不要蓋上螢幕：$output"
    [ ! -e "$dir/keychain" ] || fail "沒有輸入密碼時不應存入鑰匙圈"

    # 剛輸入過密碼、sudo 不會詢問時，不切換輸入法
    printf '0' > "$dir/state"
    : > "$dir/ascii.log"
    output=$(MOCK_SUDO_CACHED=1 run_keep_awake /bin/true < /dev/null) || fail "剛輸入過密碼時執行失敗：$output"
    [ ! -s "$dir/ascii.log" ] || fail "sudo 不會詢問密碼時不應切換輸入法"

    # 原本就關閉睡眠時，結束後維持關閉
    printf '1' > "$dir/state"
    output=$(printf 'secret\n' | run_keep_awake /bin/true) || fail "原本關閉睡眠時執行失敗：$output"
    [ "$(cat "$dir/state")" = 1 ] || fail "原本已關閉睡眠時，結束後不應改回會睡眠"

    # 取不到管理者權限時仍執行指令，並提示不要蓋上螢幕
    printf '0' > "$dir/state"
    rm -f "$dir/keychain"
    output=$(printf 'secret\nsecret\nsecret\n' | MOCK_SUDO_FAIL=1 run_keep_awake /bin/bash -c 'echo ran') \
        || fail "取不到權限時仍應執行指令：$output"
    [[ "$output" = *"ran"* ]] || fail "取不到權限時沒有執行指令：$output"
    [[ "$output" = *"請不要蓋上螢幕"* ]] || fail "取不到權限時應提示不要蓋上螢幕：$output"
    [ "$(cat "$dir/state")" = 0 ] || fail "取不到權限時不應改動睡眠設定"

    # 防止睡眠程式被強制結束時，仍會恢復睡眠設定
    printf '0' > "$dir/state"
    MOCK_PMSET_STATE="$dir/state" KAIROS_SUDO_BIN="$mock_bin/sudo" KAIROS_PMSET_BIN="$mock_bin/pmset" \
        KAIROS_CAFFEINATE_BIN="$mock_bin/missing-caffeinate" \
        KAIROS_ASCII_INPUT_SCRIPT="$mock_bin/ascii-input" MOCK_ASCII_LOG="$dir/ascii.log" \
        KAIROS_SECURITY_BIN="$mock_bin/security" MOCK_KEYCHAIN="$dir/keychain" \
        /bin/bash "$ROOT/keep_awake.sh" /bin/sleep 30 <<< secret > /dev/null 2>&1 &
    wrapper_pid=$!
    waited=0
    while [ "$(cat "$dir/state")" != 1 ]; do
        [ "$waited" -lt 50 ] || fail "強制結束測試：未關閉睡眠"
        sleep 0.1
        waited=$((waited + 1))
    done
    pkill -P "$wrapper_pid" sleep 2> /dev/null
    kill -9 "$wrapper_pid"
    wait "$wrapper_pid" 2> /dev/null
    waited=0
    while [ "$(cat "$dir/state")" != 0 ]; do
        [ "$waited" -lt 50 ] || fail "防止睡眠程式被強制結束後，睡眠設定未恢復"
        sleep 0.1
        waited=$((waited + 1))
    done

    # 沒有 pmset（不是 macOS）時直接執行指令
    output=$(KAIROS_PMSET_BIN="$mock_bin/missing-pmset" /bin/bash "$ROOT/keep_awake.sh" /bin/bash -c 'echo direct' 2>&1) \
        || fail "沒有 pmset 時執行失敗：$output"
    [ "$output" = "direct" ] || fail "沒有 pmset 時應直接執行指令：$output"
}

test_syntax
test_keep_awake
test_multi_select
test_search_select
test_cloud_offline
test_afterraw_redo_arguments
test_afterraw_file_arguments
test_afterraw_split_existing_psd
test_afterraw_cleanup_outputs_without_raw
test_afterraw_output_modes_cleanup
test_afterraw_no_export_layers
test_afterraw_denoise_target
test_organize_raw_by_date
test_rename_raw
test_dashboard

printf 'Kairos 測試全部通過。\n'
