#!/bin/bash
#
# SPDX-FileCopyrightText: The LineageOS Project
# SPDX-License-Identifier: Apache-2.0
#

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCHES_DIR="${SCRIPT_DIR}/patches-source"

MODE="apply"
QUIET=0

while [ $# -gt 0 ]; do
    case "$1" in
        -c|--check|--status)
            MODE="check"
            ;;
        -a|--apply)
            MODE="apply"
            ;;
        -q|--quiet)
            QUIET=1
            ;;
        -h|--help)
            echo "Usage: $(basename "$0") [--apply | --check] [--quiet]"
            exit 0
            ;;
        *)
            echo "[!] apply-source-patches.sh: Unknown option '$1'" >&2
            exit 2
            ;;
    esac
    shift
done

# Locate Android build top
if [ -z "${ANDROID_BUILD_TOP:-}" ]; then
    curr_dir="$SCRIPT_DIR"
    while [ "$curr_dir" != "/" ]; do
        if [ -f "$curr_dir/build/make/envsetup.sh" ]; then
            ANDROID_BUILD_TOP="$curr_dir"
            break
        fi
        curr_dir="$(dirname "$curr_dir")"
    done
fi

if [ -z "${ANDROID_BUILD_TOP:-}" ] || [ ! -d "$ANDROID_BUILD_TOP" ]; then
    echo "[!] WARNING: apply-source-patches.sh: Could not find ANDROID_BUILD_TOP" >&2
    exit 1
fi

if [ ! -d "$PATCHES_DIR" ]; then
    echo "[!] WARNING: apply-source-patches.sh: Patches directory missing at $PATCHES_DIR" >&2
    exit 1
fi

extract_patch_subject() {
    # Unfold RFC2822 multi-line Subject headers and strip [PATCH ...] prefix
    awk '
        /^Subject: / {
            sub(/^Subject: /, "")
            subj = $0
            in_subj = 1
            next
        }
        in_subj && /^[ \t]+/ {
            sub(/^[ \t]+/, " ")
            subj = subj $0
            next
        }
        in_subj { exit }
        END {
            sub(/^\[PATCH[^]]*\][ \t]*/, "", subj)
            print subj
        }
    ' "$1"
}

is_patch_applied() {
    local target_repo="$1"
    local patch="$2"
    local patch_subject

    patch_subject="$(extract_patch_subject "$patch")"

    # Check 1: Is commit already in git log?
    if [ -n "$patch_subject" ] && git -C "$target_repo" log -n 50 --format=%s 2>/dev/null | grep -Fqx "$patch_subject"; then
        return 0
    fi

    # Check 2: Are code changes already present in working tree or HEAD?
    if git -C "$target_repo" apply --check -R "$patch" 2>/dev/null; then
        return 0
    fi

    return 1
}

C_BOLD=""
C_GREEN=""
C_CYAN=""
C_RESET=""
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_BOLD=$'\033[1m'
    C_GREEN=$'\033[32m'
    C_CYAN=$'\033[36m'
    C_RESET=$'\033[0m'
fi

C_ERR_RED=""
C_ERR_BOLD_RED=""
C_ERR_RESET=""
if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    C_ERR_RED=$'\033[31m'
    C_ERR_BOLD_RED=$'\033[1;31m'
    C_ERR_RESET=$'\033[0m'
fi

patches=()
max_repo_len=18
while IFS= read -r patch; do
    [ -z "$patch" ] && continue
    patches+=("$patch")
    rel_path="${patch#$PATCHES_DIR/}"
    repo_rel="$(dirname "$rel_path")"
    if [ "${#repo_rel}" -gt "$max_repo_len" ]; then
        max_repo_len="${#repo_rel}"
    fi
done < <(find "$PATCHES_DIR" -type f -name "*.patch" | sort)

total_count="${#patches[@]}"
if [ "$total_count" -eq 0 ]; then
    printf '%s>> Warning: No .patch files found in %s%s\n' "$C_ERR_BOLD_RED" "$PATCHES_DIR" "$C_ERR_RESET" >&2
    exit 1
fi

log_patch() {
    local badge="$1"
    local color="$2"
    local reset="$3"
    local repo_rel="$4"
    local status="$5"
    local patch_name="$6"
    local pad=""
    [ "${#badge}" -eq 3 ] && pad=" "
    printf '  %s%s%s%s  %-*s  %-17s  %s\n' \
        "$color" "$badge" "$reset" "$pad" "$max_repo_len" "$repo_rel" "$status" "$patch_name"
}

[ "$QUIET" -eq 0 ] && printf '%s>> miuicamera-pudding :: source patches (%s)%s\n' "$C_BOLD" "$MODE" "$C_RESET"

applied_count=0
unapplied_count=0
failed_count=0

for patch in "${patches[@]}"; do
    rel_path="${patch#$PATCHES_DIR/}"
    repo_rel="$(dirname "$rel_path")"
    target_repo="$ANDROID_BUILD_TOP/$repo_rel"
    patch_name="$(basename "$patch")"

    if [ ! -d "$target_repo/.git" ] && [ ! -f "$target_repo/.git" ]; then
        log_patch "[!]" "$C_ERR_RED" "$C_ERR_RESET" "$repo_rel" "Not a git repo" "$patch_name" >&2
        failed_count=$((failed_count + 1))
        continue
    fi

    if is_patch_applied "$target_repo" "$patch"; then
        [ "$QUIET" -eq 0 ] && log_patch "[OK]" "$C_GREEN" "$C_RESET" "$repo_rel" "Already applied" "$patch_name"
        applied_count=$((applied_count + 1))
        continue
    fi

    if [ "$MODE" = "check" ]; then
        log_patch "[!]" "$C_ERR_RED" "$C_ERR_RESET" "$repo_rel" "Patch NOT applied" "$patch_name" >&2
        unapplied_count=$((unapplied_count + 1))
        continue
    fi

    # Check if patch can apply cleanly
    if git -C "$target_repo" apply --check "$patch" 2>/dev/null; then
        # Try git am -3 first to preserve author & commit info
        if git -C "$target_repo" am -3 "$patch" >/dev/null 2>&1; then
            [ "$QUIET" -eq 0 ] && log_patch "[+]" "$C_CYAN" "$C_RESET" "$repo_rel" "Applied" "$patch_name"
            applied_count=$((applied_count + 1))
        else
            # Abort any failed am state before falling back to git apply
            git -C "$target_repo" am --abort >/dev/null 2>&1 || true
            if git -C "$target_repo" apply "$patch" 2>/dev/null; then
                [ "$QUIET" -eq 0 ] && log_patch "[+]" "$C_CYAN" "$C_RESET" "$repo_rel" "Applied (tree)" "$patch_name"
                applied_count=$((applied_count + 1))
            else
                log_patch "[!]" "$C_ERR_RED" "$C_ERR_RESET" "$repo_rel" "Failed to apply" "$patch_name" >&2
                failed_count=$((failed_count + 1))
            fi
        fi
    else
        log_patch "[!]" "$C_ERR_RED" "$C_ERR_RESET" "$repo_rel" "Failed to apply" "$patch_name" >&2
        failed_count=$((failed_count + 1))
    fi
done

if [ "$MODE" = "check" ]; then
    if [ "$unapplied_count" -gt 0 ] || [ "$failed_count" -gt 0 ]; then
        printf '%s>> Warning: %s/%s applied, %s unapplied, %s failed%s\n' \
            "$C_ERR_BOLD_RED" "$applied_count" "$total_count" "$unapplied_count" "$failed_count" "$C_ERR_RESET" >&2
        exit 1
    fi
    [ "$QUIET" -eq 0 ] && printf '%s>> Done: %s/%s applied%s\n' \
        "${C_BOLD}${C_GREEN}" "$applied_count" "$total_count" "$C_RESET"
    exit 0
fi

if [ "$failed_count" -gt 0 ]; then
    printf '%s>> Warning: %s/%s applied, %s failed%s\n' \
        "$C_ERR_BOLD_RED" "$applied_count" "$total_count" "$failed_count" "$C_ERR_RESET" >&2
    exit 1
fi

[ "$QUIET" -eq 0 ] && printf '%s>> Done: %s/%s applied%s\n' \
    "${C_BOLD}${C_GREEN}" "$applied_count" "$total_count" "$C_RESET"
exit 0
